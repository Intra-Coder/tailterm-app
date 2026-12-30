package tech.intrador.tailterm.files

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.file.Files
import java.security.MessageDigest
import java.time.Instant
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.measureTimedValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.connectbot.sshlib.SftpAttributes
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpOpenFlag
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.SftpStatusCode
import org.connectbot.sshlib.SshException
import tech.intrador.tailterm.files.RemotePath.childPath
import tech.intrador.tailterm.files.RemotePath.extensionOf
import tech.intrador.tailterm.files.RemotePath.nameOf
import tech.intrador.tailterm.files.RemotePath.normalize
import tech.intrador.tailterm.files.RemotePath.parentOf
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.CommandResult
import tech.intrador.tailterm.session.SshLogin
import tech.intrador.tailterm.session.ignoringFailure
import tech.intrador.tailterm.session.runCommand

/** Remote files on one logged-in SSH connection through its SFTP subsystem. */
internal class SftpRemoteFiles(
    private val login: SshLogin,
    private val sftp: SftpClient,
    private val dispatcher: CoroutineDispatcher,
) : RemoteFiles {
    @Volatile
    private var homePath: String? = null

    private val closed = AtomicBoolean(false)

    override suspend fun home(): String = withContext(dispatcher) {
        homePath ?: mappingTransportFailures { sftp.realpath(".").orThrow() }.also { homePath = it }
    }

    override suspend fun list(path: String, showHidden: Boolean): List<FileEntry> = withContext(dispatcher) {
        mappingTransportFailures {
            val listed = sftp.listdir(path).orThrow()
                .filterNot { it.filename == "." || it.filename == ".." || !showHidden && it.filename.startsWith('.') }
            // The folder as the Machine resolves it, read once and only when a link needs it:
            // a relative link target starts from the folder that physically holds the link.
            val physicalFolder = if (listed.any { kindOf(it.attrs.permissions) == FileKind.LINK }) {
                trace("/", ArrayDeque<String>().also { it.pushTarget(path) }, links = 0)
            } else {
                null
            }
            // Each link takes several round trips of its own, so several links are read at once.
            val window = Semaphore(LINK_WINDOW)
            val entries = coroutineScope {
                listed.map { raw ->
                    val kind = kindOf(raw.attrs.permissions)
                    if (kind == FileKind.LINK) {
                        async { window.withPermit { linkEntry(path, raw.filename, raw.attrs, physicalFolder!!) } }
                    } else {
                        CompletableDeferred(
                            fileEntry(childPath(path, raw.filename), raw.filename, kind, null, raw.attrs),
                        )
                    }
                }.awaitAll()
            }
            inListingOrder(entries, first = { it.isFolder }, nameOf = { it.name })
        }
    }

    override suspend fun resolve(path: String, currentFolder: String): FileEntry = withContext(dispatcher) {
        mappingTransportFailures { resolveAbsolutePath(absolutePath(path, currentFolder, home())) }
    }

    override suspend fun resolveListedPath(path: String): FileEntry = withContext(dispatcher) {
        require(path.startsWith('/'))
        mappingTransportFailures { resolveAbsolutePath(path) }
    }

    private suspend fun resolveAbsolutePath(path: String): FileEntry {
        val target = resolution(path).orThrow()
        return fileEntry(target.path, nameOf(target.path), kindOf(target.attrs.permissions), targetKind = null, target.attrs)
    }

    /**
     * [block], with a lost connection that sshlib throws, instead of returning an IoError, read as
     * the disconnect it is: a changed host key or a plain drop. A request caught while its queue
     * closes gets an [SshException] or the queue's own [CancellationException], which nobody
     * asked for: only a cancelled caller sees a cancellation.
     */
    private suspend fun <T> mappingTransportFailures(block: suspend () -> T): T = try {
        block()
    } catch (e: SshException) {
        throw RemoteFilesException(disconnected(e.message))
    } catch (e: CancellationException) {
        currentCoroutineContext().ensureActive()
        throw RemoteFilesException(disconnected(e.message))
    }

    override fun openAction(entry: FileEntry): OpenAction = RemoteFiles.openActionForName(entry.name)

    override suspend fun download(
        path: String,
        destinationFolder: File,
        maxBytes: Long,
        onProgress: (DownloadProgress) -> Unit,
    ): File {
        var target: File? = null
        var partial: File? = null
        var handle: SftpFileHandle? = null
        try {
            return withContext(dispatcher) {
                val total = mappingTransportFailures { sftp.stat(path).orThrow() }.size ?: 0L
                if (total > maxBytes) {
                    throw RemoteFilesException(RemoteFilesError.TooLarge(total))
                }
                if (destinationFolder.exists() && !destinationFolder.isDirectory) {
                    throw RemoteFilesException(RemoteFilesError.Failure("The cache path is not a folder"))
                }
                if (!destinationFolder.isDirectory && !destinationFolder.mkdirs() && !destinationFolder.isDirectory) {
                    throw RemoteFilesException(RemoteFilesError.Failure("Cannot create the cache folder"))
                }
                val extension = extensionOf(path.substringAfterLast('/'))
                val suffix = if (extension.isEmpty()) "" else ".$extension"
                val targetFile = File(destinationFolder, UUID.randomUUID().toString() + suffix)
                val partialFile = File(destinationFolder, ".${targetFile.name}.part")
                target = targetFile
                partial = partialFile
                val openHandle = mappingTransportFailures { sftp.open(path, setOf(SftpOpenFlag.READ)).orThrow() }
                handle = openHandle
                onProgress(DownloadProgress(0L, total))
                partialFile.outputStream().use { output ->
                    mappingTransportFailures { copyContent(openHandle, output, total, maxBytes, onProgress) }
                }
                closeHandle(openHandle)
                handle = null
                Files.move(partialFile.toPath(), targetFile.toPath())
                targetFile
            }
        } catch (e: Throwable) {
            // Cancellation can arrive after the last read, during the close, the rename or the
            // hand-back: neither the partial nor the finished file may survive it.
            withContext(NonCancellable) {
                closeHandle(handle)
                partial?.delete()
                target?.delete()
            }
            when (e) {
                is CancellationException -> throw e
                is RemoteFilesException -> throw e
                else -> throw RemoteFilesException(RemoteFilesError.Failure(e.message))
            }
        }
    }

    /** A read's [result], how long it [took], and how many reads the network held with it, itself included. */
    private class TimedRead(val result: SftpResult<ByteArray?>, val took: Duration, val inFlight: Int) {
        /**
         * How many reads the network answers within [READ_AHEAD], at the pace it answered this
         * one. Always one, so a slow network is never asked for more than a chunk at a time.
         */
        val window: Int get() = (inFlight * (READ_AHEAD / took)).toInt().coerceIn(1, READ_WINDOW)
    }

    /**
     * Copies the file behind [handle] to [output], several chunks at a time. Replies share the
     * network and each must arrive before its request expires, so the first read goes alone and
     * every reply says how many may wait together ([READ_AHEAD]).
     */
    private suspend fun copyContent(
        handle: SftpFileHandle,
        output: OutputStream,
        total: Long,
        maxBytes: Long,
        onProgress: (DownloadProgress) -> Unit,
    ) = coroutineScope {
        var downloaded = 0L
        fun write(chunk: ByteArray) {
            ensureActive()
            val end = downloaded + chunk.size
            if (end > maxBytes) throw RemoteFilesException(RemoteFilesError.TooLarge(end))
            output.write(chunk)
            downloaded = end
            onProgress(DownloadProgress(downloaded, total))
        }

        val pending = ArrayDeque<Deferred<TimedRead>>(READ_WINDOW)
        var window = 1
        var nextOffset = 0L
        try {
            while (downloaded < total) {
                while (nextOffset < total && pending.size < window) {
                    val offset = nextOffset
                    val length = minOf(CHUNK.toLong(), total - offset).toInt()
                    val inFlight = pending.count { !it.isCompleted } + 1
                    pending.addLast(
                        async {
                            val (result, took) = measureTimedValue { sftp.read(handle, offset, length) }
                            TimedRead(result, took, inFlight)
                        },
                    )
                    nextOffset += length
                }

                val end = downloaded + minOf(CHUNK.toLong(), total - downloaded)
                val read = pending.removeFirst().await()
                window = read.window
                var reply = read.result
                while (true) {
                    val chunk = reply.orThrow()
                    if (chunk == null || chunk.isEmpty()) return@coroutineScope
                    if (chunk.size > end - downloaded) {
                        throw RemoteFilesException(RemoteFilesError.Failure("SFTP read exceeded the requested size"))
                    }
                    write(chunk)
                    if (downloaded == end) break
                    // A short reply need not be EOF. Fill the gap before writing the next range.
                    reply = sftp.read(handle, downloaded, (end - downloaded).toInt())
                }
            }
        } finally {
            // Discard speculative reads after an early EOF. The scope joins them before close.
            pending.forEach { it.cancel() }
        }

        // Stat can be stale or report no size. The transfer still ends at EOF, not at stat's size.
        while (true) {
            ensureActive()
            val chunk = sftp.read(handle, downloaded, CHUNK).orThrow()
            if (chunk == null || chunk.isEmpty()) break
            write(chunk)
        }
    }

    override suspend fun readText(path: String): RemoteText = withContext(dispatcher) {
        mappingTransportFailures {
            val handle = sftp.open(path, setOf(SftpOpenFlag.READ), SftpAttributes()).orThrow()
            try {
                val attributes = sftp.fstat(handle).orThrow()
                val size = attributes.size ?: 0L
                if (size > TEXT_EDIT_LIMIT) throw RemoteFilesException(RemoteFilesError.TooLarge(size))
                val bytes = ByteArrayOutputStream()
                    .also { copyContent(handle, it, size, TEXT_EDIT_LIMIT) {} }
                    .toByteArray()
                val content = decodeUtf8(bytes)
                    ?: throw RemoteFilesException(RemoteFilesError.NotText)
                val (text, format) = forEditor(content)
                RemoteText(text, versionOf(attributes, bytes), format)
            } finally {
                closeHandle(handle)
            }
        }
    }

    override suspend fun saveText(
        path: String,
        text: String,
        expectedVersion: FileVersion,
        format: TextFormat,
        overwrite: Boolean,
    ): FileVersion = withContext(dispatcher) {
        mappingTransportFailures { stageAndReplace(path, text, expectedVersion, format, overwrite) }
    }

    private suspend fun stageAndReplace(
        path: String,
        text: String,
        expectedVersion: FileVersion,
        format: TextFormat,
        overwrite: Boolean,
    ): FileVersion {
        val content = forFile(text, format).encodeToByteArray()
        if (content.size > TEXT_EDIT_LIMIT) {
            throw RemoteFilesException(RemoteFilesError.TooLarge(content.size.toLong()))
        }
        // Saved through every link on the path, so a link stays a link and its target changes.
        val target = resolution(if (path.startsWith("/")) path else childPath(home(), path)).orThrow()
        val original = target.path
        val attrs = target.attrs
        val group = attrs.gid ?: throw RemoteFilesException(RemoteFilesError.PermissionDenied)
        val permissions = attrs.permissions?.and(MODE_BITS)
            ?: throw RemoteFilesException(RemoteFilesError.PermissionDenied)
        // A writable folder alone must not allow edits to a file the Login user cannot write.
        sftp.close(sftp.open(original, setOf(SftpOpenFlag.WRITE), SftpAttributes()).orThrow()).orThrow()
        val temporary = childPath(parentOf(original), ".tailterm-save-${UUID.randomUUID()}")
        val flags = setOf(SftpOpenFlag.WRITE, SftpOpenFlag.CREATE, SftpOpenFlag.EXCLUDE)
        val handle = sftp.open(temporary, flags, SftpAttributes(permissions = OWNER_ONLY)).orThrow()
        return try {
            val staged = writeStagedFile(handle, content, group, permissions)
            val version = versionOf(staged, content)
            replace(temporary, original, group, permissions, expectedVersion.takeUnless { overwrite })
            version
        } catch (e: Throwable) {
            withContext(NonCancellable) { ignoringFailure { sftp.remove(temporary) } }
            throw e
        }
    }

    private suspend fun closeHandle(handle: SftpFileHandle?) {
        if (handle == null) return
        withContext(NonCancellable) {
            try {
                sftp.close(handle)
            } catch (_: Throwable) {
                // The transfer's own result is what matters; a close failure after a drop is moot.
            }
        }
    }

    private suspend fun writeStagedFile(
        handle: SftpFileHandle,
        content: ByteArray,
        group: Int,
        permissions: Int,
    ): SftpAttributes {
        var closed = false
        try {
            val staged = sftp.fstat(handle).orThrow()
            if (staged.gid != group) {
                // SFTP v3 sends UID and GID together. Keep the staged file's UID.
                val owner = staged.uid ?: throw RemoteFilesException(RemoteFilesError.PermissionDenied)
                sftp.fsetstat(handle, SftpAttributes(uid = owner, gid = group)).orThrow()
                if (sftp.fstat(handle).orThrow().gid != group) {
                    throw RemoteFilesException(RemoteFilesError.PermissionDenied)
                }
            }
            var offset = 0
            while (offset < content.size) {
                val end = minOf(offset + CHUNK, content.size)
                sftp.write(handle, offset.toLong(), content.copyOfRange(offset, end)).orThrow()
                offset = end
            }
            sftp.fsetstat(handle, SftpAttributes(permissions = permissions)).orThrow()
            val finished = sftp.fstat(handle).orThrow()
            closed = true
            // Some servers report a failed write only when the file is closed.
            sftp.close(handle).orThrow()
            return finished
        } finally {
            if (!closed) closeHandle(handle)
        }
    }

    private suspend fun replace(
        temporary: String,
        original: String,
        group: Int,
        permissions: Int,
        expectedVersion: FileVersion?,
    ) {
        // The folder lock also covers alternate spellings on case-insensitive filesystems.
        val lock = childPath(parentOf(original), ".tailterm-save-lock")
        val args = listOf(
            SAVE_SCRIPT, "tailterm-save", temporary, original, lock,
            group.toUInt().toString(), permissions.toString(),
            expectedVersion?.size?.toString().orEmpty(),
            expectedVersion?.modifiedAt?.epochSecond?.toString().orEmpty(),
            expectedVersion?.sha256.orEmpty(),
        )
        val command = args.joinToString(separator = " ", prefix = "sh -c ", postfix = " 2>&1", transform = ::shellQuoted)
        when (val result = login.runCommand(command)) {
            is CommandResult.Completed -> when (result.exitStatus) {
                0L -> Unit
                SAVE_CONFLICT -> throw RemoteFilesException(RemoteFilesError.Conflict)
                SAVE_PERMISSION_DENIED -> throw RemoteFilesException(RemoteFilesError.PermissionDenied)
                SAVE_NOT_FOUND -> throw RemoteFilesException(RemoteFilesError.NotFound)
                else -> throw RemoteFilesException(RemoteFilesError.Failure(result.output.trim()))
            }

            is CommandResult.Refused -> {
                // Distinguish a refused command on a healthy connection from a drop or changed key.
                sftp.stat(original).orThrow()
                throw RemoteFilesException(RemoteFilesError.Failure("The Machine refused to run the save: ${result.detail}"))
            }

            is CommandResult.Failed -> throw RemoteFilesException(
                disconnected((result.reason as? CloseReason.Dropped)?.detail),
            )
        }
    }

    override suspend fun close() {
        if (!closed.compareAndSet(false, true)) return
        withContext(NonCancellable + Dispatchers.IO) {
            ignoringFailure { sftp.close() }
            login.close()
        }
    }

    /**
     * The row for the link [name] in [parent], by the same rule a tap opens with. When the folder
     * traced to its physical path ([folder]), the link is walked on from there, its own LSTAT
     * included, without the folder's own STAT, which a tap of the link never asks; otherwise the
     * link's whole path is walked from the root, as the tap walks it. The walk's READLINK of the
     * link, when it got that far, is the target as written, success or refusal alike; only a
     * link the walk never read is read once here, so a target the Machine still reveals is shown,
     * and none is invented.
     */
    private suspend fun linkEntry(parent: String, name: String, attrs: SftpAttributes, folder: Trace): FileEntry {
        val path = childPath(parent, name)
        val hop: LinkRead
        val resolution = if (folder is Trace.Reached) {
            hop = LinkRead(childPath(folder.path, name))
            walk(folder.path, ArrayDeque(listOf(name)), links = folder.links, read = hop, fromIsFolder = folder.isFolder)
        } else {
            hop = LinkRead(path)
            walk("/", ArrayDeque<String>().also { it.pushTarget(path) }, links = 0, read = hop)
        }
        val written = if (hop.attempted) {
            hop.target
        } else {
            when (val read = sftp.readlink(path)) {
                is SftpResult.Success -> read.value
                is SftpResult.ServerError -> null
                else -> read.orThrow()
            }
        }
        val resolved = resolution as? Resolution.Resolved
        return fileEntry(
            path = path,
            name = name,
            kind = FileKind.LINK,
            targetKind = resolved?.let { kindOf(it.attrs.permissions) },
            attrs = resolved?.attrs ?: attrs,
        ).copy(
            targetPath = written,
            resolvedTargetPath = resolved?.path,
            targetState = when (resolution) {
                is Resolution.Resolved -> LinkTargetState.RESOLVED
                Resolution.Missing -> LinkTargetState.MISSING
                Resolution.Inaccessible -> LinkTargetState.INACCESSIBLE
                Resolution.Cyclic -> LinkTargetState.CYCLIC
                is Resolution.Unknown -> LinkTargetState.UNKNOWN
            },
        )
    }

    private fun fileEntry(
        path: String,
        name: String,
        kind: FileKind,
        targetKind: FileKind?,
        attrs: SftpAttributes,
    ) = FileEntry(
        path = path,
        name = name,
        kind = kind,
        targetKind = targetKind,
        size = attrs.size ?: 0L,
        modifiedAt = modifiedAtOf(attrs),
        permissions = attrs.permissions ?: 0,
        hidden = name.startsWith('.'),
    )

    /** What a walk's READLINK of the link at [path] answered: [target] as written, null when refused. */
    private class LinkRead(val path: String) {
        var attempted = false
        var target: String? = null
    }

    /**
     * Where one path leads: the one rule behind a listing row, a tap, a jump and a save, so a row
     * never promises what its tap will not do.
     */
    private sealed interface Resolution {
        /** The chain ends at [path], whose STAT answered [attrs]: what opening it reads. */
        data class Resolved(val path: String, val attrs: SftpAttributes) : Resolution

        /** Some hop of the chain, or the final target, does not exist or is not a folder where one is needed. */
        data object Missing : Resolution

        /** The chain exists but the Login user may not traverse, follow or read it. */
        data object Inaccessible : Resolution

        /** The chain never ends: more than [MAX_LINKS] links, as Linux's ELOOP. */
        data object Cyclic : Resolution

        /** The server refused the chain for another reason, kept as its typed [error]. */
        data class Unknown(val error: RemoteFilesError) : Resolution
    }

    private fun Resolution.orThrow(): Resolution.Resolved = when (this) {
        is Resolution.Resolved -> this
        Resolution.Missing -> throw RemoteFilesException(RemoteFilesError.NotFound)
        Resolution.Inaccessible -> throw RemoteFilesException(RemoteFilesError.PermissionDenied)
        Resolution.Cyclic -> throw RemoteFilesException(RemoteFilesError.Failure("Too many levels of symbolic links"))
        is Resolution.Unknown -> throw RemoteFilesException(error)
    }

    /** [absolute] resolved from the root, as [walk] reads it. */
    private suspend fun resolution(absolute: String): Resolution =
        walk("/", ArrayDeque<String>().also { it.pushTarget(absolute) }, links = 0)

    /**
     * The path components of [target] queued ahead of what is pending, as the kernel reads them:
     * empty components between slashes vanish, and a trailing slash is kept as a final `.`, so
     * `file.txt/` still requires a folder, as POSIX pathname resolution says of trailing slashes.
     */
    private fun ArrayDeque<String>.pushTarget(target: String) {
        val segments = target.split('/').filter { it.isNotEmpty() }
        if (target.endsWith('/') && segments.isNotEmpty()) addFirst(".")
        for (index in segments.indices.reversed()) addFirst(segments[index])
    }

    /**
     * The [pending] components walked from the folder [from] as the Machine's kernel resolves
     * them: every component after the first needs a folder before it (`.` and `..` included, as
     * ENOTDIR says), every link is followed where it points — relative targets from the folder
     * that holds the link — and the final path is read with STAT, exactly as opening it reads it.
     * [links] counts links already followed toward the bound, [MAX_LINKS], as Linux's MAXSYMLINKS;
     * [read] records what READLINK answered for its one link, if the walk asked.
     * A dropped connection is not a classification: transport and protocol failures throw, exactly
     * as the SFTP operations do.
     */
    private suspend fun walk(
        from: String,
        pending: ArrayDeque<String>,
        links: Int,
        read: LinkRead? = null,
        fromIsFolder: Boolean = true,
    ): Resolution = when (val traced = trace(from, pending, links, read, fromIsFolder)) {
        is Trace.Stopped -> traced.resolution
        is Trace.Reached -> when (val stat = sftp.stat(traced.path)) {
            is SftpResult.Success -> Resolution.Resolved(traced.path, stat.value)
            else -> classify(stat)
        }
    }

    /** Where a [trace] of a path's components ended, before any STAT of the end itself. */
    private sealed interface Trace {
        /**
         * Every component resolved to [path]; [isFolder] says whether that path is a folder, and
         * [links] counts the links followed on the way, toward [MAX_LINKS].
         */
        data class Reached(val path: String, val isFolder: Boolean, val links: Int) : Trace

        /** A component, a link on the way or the link bound stopped the trace, as [resolution]. */
        data class Stopped(val resolution: Resolution) : Trace
    }

    /**
     * The [pending] components walked from [from] as [walk] reads them, up to but not including
     * the final STAT: the prefix a folder and a link inside it share.
     */
    private suspend fun trace(
        from: String,
        pending: ArrayDeque<String>,
        links: Int,
        read: LinkRead? = null,
        fromIsFolder: Boolean = true,
    ): Trace {
        var current = from
        var currentIsFolder = fromIsFolder
        var followed = links
        while (pending.isNotEmpty()) {
            val segment = pending.removeFirst()
            if (!currentIsFolder) return Trace.Stopped(Resolution.Missing)
            when (segment) {
                "." -> Unit
                ".." -> current = parentOf(current)
                else -> {
                    val candidate = childPath(current, segment)
                    val attrs = when (val result = sftp.lstat(candidate)) {
                        is SftpResult.Success -> result.value
                        else -> return Trace.Stopped(classify(result))
                    }
                    when (kindOf(attrs.permissions)) {
                        FileKind.LINK -> {
                            if (++followed > MAX_LINKS) return Trace.Stopped(Resolution.Cyclic)
                            val result = sftp.readlink(candidate)
                            if (read != null && !read.attempted && candidate == read.path) {
                                read.attempted = true
                                read.target = (result as? SftpResult.Success)?.value
                            }
                            val target = when (result) {
                                is SftpResult.Success -> result.value
                                else -> return Trace.Stopped(classify(result))
                            }
                            if (target.startsWith("/")) current = "/"
                            pending.pushTarget(target)
                        }

                        FileKind.FOLDER -> current = candidate
                        FileKind.FILE -> {
                            current = candidate
                            currentIsFolder = false
                        }
                    }
                }
            }
        }
        return Trace.Reached(current, currentIsFolder, followed)
    }

    /** The classification of a failed SFTP step; transport failures throw instead of returning. */
    private suspend fun <T> classify(result: SftpResult<T>): Resolution = when (result) {
        is SftpResult.Success -> error("A success is not a classification")
        is SftpResult.ServerError -> when (val error = result.error) {
            RemoteFilesError.NotFound -> Resolution.Missing
            RemoteFilesError.PermissionDenied -> Resolution.Inaccessible
            else -> Resolution.Unknown(error)
        }

        is SftpResult.ProtocolError, is SftpResult.IoError -> {
            result.orThrow()
            error("unreachable")
        }
    }

    private suspend fun <T> SftpResult<T>.orThrow(): T = when (this) {
        is SftpResult.Success -> value
        is SftpResult.ServerError -> throw RemoteFilesException(error)

        is SftpResult.ProtocolError -> throw RemoteFilesException(
            if (sftp.isOpen) RemoteFilesError.Failure(message) else disconnected(message),
        )

        is SftpResult.IoError -> throw RemoteFilesException(disconnected(cause.message))
    }

    /** The one reading of a server's status reply, whether a step throws it or a walk classifies it. */
    private val SftpResult.ServerError.error: RemoteFilesError
        get() = when (statusCode) {
            SftpStatusCode.NO_SUCH_FILE -> RemoteFilesError.NotFound
            SftpStatusCode.PERMISSION_DENIED -> RemoteFilesError.PermissionDenied
            else -> RemoteFilesError.Failure(message)
        }

    /**
     * Why the connection is gone: a Machine that presented another host key at a re-exchange is a
     * mismatch, as it is for a Session; anything else is a plain disconnect.
     */
    private suspend fun disconnected(detail: String?): RemoteFilesError {
        if (closed.get()) return RemoteFilesError.Disconnected(detail)
        return when (val reason = login.closeReason(CloseReason.Dropped(detail))) {
            is CloseReason.HostKeyMismatch -> RemoteFilesError.HostKeyMismatch(reason.presented)
            else -> RemoteFilesError.Disconnected(detail)
        }
    }

    private companion object {
        /** Bytes per SFTP read or write: what pkg/sftp serves per read, well below every packet limit. */
        const val CHUNK = 32 * 1024

        /** At most 512 KiB of one file's chunks are in flight or waiting to be written. */
        const val READ_WINDOW = 16

        /**
         * How much of a file, in time, is asked for ahead. sshlib fails a request not answered in
         * 30 s; the margin is for a network that slows down after the reads were sent.
         */
        val READ_AHEAD = 2.seconds

        /** A folder's links read at once. Their replies are small, so no network makes them expire. */
        const val LINK_WINDOW = 16

        /** Permission bits copied to the replacement; the file-type bits are left out. */
        const val MODE_BITS = 0b111_111_111_111 // 0o7777

        const val OWNER_ONLY = 0b110_000_000 // 0o600

        /** Links followed in one path before giving up, as Linux's MAXSYMLINKS. */
        const val MAX_LINKS = 40

        /**
         * [value] as one literal word for a POSIX shell: inside single quotes nothing is special
         * (spaces, `"`, `\`, `$`, backticks, newlines), and each `'` closes the quotes, adds an
         * escaped quote and reopens them.
         */
        fun shellQuoted(value: String): String = "'" + value.replace("'", "'\\''") + "'"

        fun versionOf(attributes: SftpAttributes, bytes: ByteArray) = FileVersion(
            size = bytes.size.toLong(),
            modifiedAt = modifiedAtOf(attributes),
            sha256 = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) },
        )

        const val SAVE_CONFLICT = 40L
        const val SAVE_PERMISSION_DENIED = 41L
        const val SAVE_NOT_FOUND = 42L

        val SAVE_SCRIPT = """
            temporary=${'$'}1 original=${'$'}2 lock=${'$'}3 group=${'$'}4 mode=${'$'}5
            size=${'$'}6 modified=${'$'}7 digest=${'$'}8
            retries=3
            # Some mkdir implementations report success if a competing mkdir won the race.
            # Noclobber excludes racing regular files. Reject existing links and special files too.
            until [ ! -e "${'$'}lock" ] && [ ! -L "${'$'}lock" ] &&
                (umask 077; set -C; : > "${'$'}lock") 2>/dev/null; do
                if [ "${'$'}retries" -eq 0 ]; then
                    echo 'Cannot acquire the save lock' >&2
                    exit 1
                fi
                retries=${'$'}((retries - 1))
                sleep 1
            done
            trap 'rm -- "${'$'}lock"' EXIT
            trap 'exit 1' HUP INT TERM

            [ ! -L "${'$'}original" ] || exit $SAVE_PERMISSION_DENIED
            [ -e "${'$'}original" ] || exit $SAVE_NOT_FOUND
            [ -f "${'$'}original" ] && [ -w "${'$'}original" ] || exit $SAVE_PERMISSION_DENIED
            if metadata=${'$'}(stat -c '%s %Y %g %f' -- "${'$'}original" 2>/dev/null); then
                set -- ${'$'}metadata
                current_mode=${'$'}((0x${'$'}4 & 07777))
            else
                metadata=${'$'}(stat -f '%z %m %g %p' -- "${'$'}original") || exit 1
                set -- ${'$'}metadata
                current_mode=${'$'}((0${'$'}4 & 07777))
            fi
            if [ -n "${'$'}digest" ]; then
                [ "${'$'}1" = "${'$'}size" ] || exit $SAVE_CONFLICT
                # Compare the same unsigned 32-bit timestamp carried by SFTP v3.
                if [ -n "${'$'}modified" ] && [ "${'$'}((${'$'}2 & 0xffffffff))" -ne "${'$'}modified" ]; then
                    exit $SAVE_CONFLICT
                fi
                if command -v sha256sum >/dev/null 2>&1; then
                    hash=${'$'}(sha256sum < "${'$'}original") || exit 1
                else
                    hash=${'$'}(shasum -a 256 < "${'$'}original") || exit 1
                fi
                [ "${'$'}{hash%% *}" = "${'$'}digest" ] || exit $SAVE_CONFLICT
            fi
            [ "${'$'}3" = "${'$'}group" ] && [ "${'$'}current_mode" -eq "${'$'}mode" ] || exit $SAVE_PERMISSION_DENIED
            mv -f -- "${'$'}temporary" "${'$'}original" || exit 1
        """.trimIndent()

        /** The modification time SFTP v3 reports as unsigned whole seconds since the epoch. */
        fun modifiedAtOf(attributes: SftpAttributes): Instant? =
            attributes.mtime?.let { Instant.ofEpochSecond(it.toUInt().toLong()) }

        /** [bytes] as UTF-8 text, or null when they are not valid UTF-8. */
        fun decodeUtf8(bytes: ByteArray): String? = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: CharacterCodingException) {
            null
        }

        val FileEntry.isFolder: Boolean
            get() = kind == FileKind.FOLDER || (kind == FileKind.LINK && targetKind == FileKind.FOLDER)

        fun kindOf(permissions: Int?): FileKind = when ((permissions ?: 0) and 0xF000) {
            0x4000 -> FileKind.FOLDER
            0xA000 -> FileKind.LINK
            else -> FileKind.FILE
        }

        fun absolutePath(path: String, currentFolder: String, home: String): String {
            val typed = path.trim()
            val absolute = when {
                typed.isEmpty() -> currentFolder.ifEmpty { home }
                typed == "~" -> home
                typed.startsWith("~/") -> childPath(home, typed.substring(2))
                typed.startsWith("~") -> childPath(home, typed.substring(1))
                typed.startsWith("/") -> typed
                else -> childPath(currentFolder.ifEmpty { home }, typed)
            }
            return normalize(absolute)
        }
    }
}
