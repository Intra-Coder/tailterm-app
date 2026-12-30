package tech.intrador.tailterm.files

import java.io.File
import java.time.Instant
import tech.intrador.tailterm.session.HostKey

/** How many bytes of a download have reached the cache, out of [totalBytes]. */
data class DownloadProgress(val downloadedBytes: Long, val totalBytes: Long)

/**
 * The app's one download cache folder, under the private cache directory Android manages.
 *
 * A dedicated subfolder, so a `FileProvider` can expose it alone. Android deletes files in the
 * cache directory as disk space is needed elsewhere, oldest first; the app also empties this
 * folder when it starts.
 */
object RemoteFileCache {
    const val DIRECTORY_NAME = "remote-files"

    /** The download cache folder inside the app's [cacheDir]. It is not created here. */
    fun directory(cacheDir: File): File = File(cacheDir, DIRECTORY_NAME)
}

/** What a remote entry is. A link also has its target's kind in [FileEntry.targetKind]. */
enum class FileKind {
    FOLDER,
    FILE,
    LINK,
}

/** What the listing knows about where a link leads. */
enum class LinkTargetState {
    /** The chain resolves to a file or folder; [FileEntry.targetKind] describes it. */
    RESOLVED,

    /** Some hop of the chain, or the final target, does not exist. */
    MISSING,

    /** The chain exists but the Login user may not traverse or read it. */
    INACCESSIBLE,

    /** The chain never ends: the links point around in a circle, as Linux's ELOOP reports. */
    CYCLIC,

    /** The server refused the chain in a way the listing cannot classify. */
    UNKNOWN,
}

/**
 * One entry of a remote folder, as SFTP reports it. A link keeps its own [name] and [path], and
 * its [kind] is [FileKind.LINK], but [targetKind], [size], [modifiedAt] and [permissions] describe
 * the target when it exists, so a link is shown and opened as what it points to.
 *
 * @property path Absolute path in the Machine's file namespace, suitable for [RemoteFiles.list];
 *   for a link, the path of the link itself.
 * @property name The file name, without its folder; for a link, the link's own name.
 * @property kind Folder, regular file or symbolic link; a link's own type, not its target's.
 * @property targetKind For a link, the kind of its target; null for a broken link, a target whose
 *   type cannot be read, or a non-link.
 * @property targetPath For a link, its target exactly as written in the link — relative to the
 *   link's folder when it does not start with `/` — even when the link is broken; null for a
 *   non-link. This is the first hop only: a chain of links ends somewhere else.
 * @property resolvedTargetPath For a link whose chain fully resolves, the absolute path of the
 *   final target; null for a non-link or a chain that does not resolve.
 * @property targetState For a link, what the listing knows about where it leads; null for a
 *   non-link.
 * @property size Size in bytes, as the server reports it; for a link, the target's size.
 * @property modifiedAt Modification time, to the whole second SFTP v3 reports; null when absent;
 *   for a link, the target's time.
 * @property permissions POSIX mode bits, including the file-type bits (`0xF000` mask); for a link,
 *   the target's bits.
 * @property hidden Whether the name starts with a dot.
 */
data class FileEntry(
    val path: String,
    val name: String,
    val kind: FileKind,
    val size: Long,
    val modifiedAt: Instant?,
    val permissions: Int,
    val hidden: Boolean,
    val targetKind: FileKind? = null,
    val targetPath: String? = null,
    val resolvedTargetPath: String? = null,
    val targetState: LinkTargetState? = null,
) {
    /**
     * True for a link that leads nowhere: its target does not exist, or the chain never ends.
     * An inaccessible target is not broken — it exists; it cannot be read.
     */
    val targetBroken: Boolean
        get() = kind == FileKind.LINK && (targetState == LinkTargetState.MISSING || targetState == LinkTargetState.CYCLIC)
}

/** What the app should do when the owner opens an entry. */
sealed interface OpenAction {
    /** Edit a Markdown or plain-text file. */
    data object EditText : OpenAction

    /** Show an image inline. */
    data object ViewImage : OpenAction

    /** Download and hand the file to another app, with [mimeType]. */
    data class OpenExternally(val mimeType: String) : OpenAction

    /** No in-app action for this type. */
    data object Unsupported : OpenAction
}

/** Why a Remote files operation failed. */
sealed interface RemoteFilesError {
    /** The path does not exist on the Machine. */
    data object NotFound : RemoteFilesError

    /** The Login user may not read or write the path. */
    data object PermissionDenied : RemoteFilesError

    /** The file changed on the Machine since it was read; nothing was written. */
    data object Conflict : RemoteFilesError

    /** The SSH connection or SFTP channel dropped. */
    data class Disconnected(val detail: String? = null) : RemoteFilesError

    /** The server refused the operation for another reason, with its [detail]. */
    data class Failure(val detail: String? = null) : RemoteFilesError

    /** The file is larger than the operation's limit; [size] is its size in bytes. */
    data class TooLarge(val size: Long) : RemoteFilesError

    /** The file's content is not valid UTF-8 text. */
    data object NotText : RemoteFilesError

    /**
     * The connection ended because the Machine presented [presented] at a key re-exchange, a key
     * other than the one checked at login, exactly as a Session ends with
     * [tech.intrador.tailterm.session.CloseReason.HostKeyMismatch].
     */
    data class HostKeyMismatch(val presented: HostKey) : RemoteFilesError
}

/** The largest file, in bytes, that [RemoteFiles.readText] opens for editing: 1 MiB. */
const val TEXT_EDIT_LIMIT: Long = 1024L * 1024L

/** The largest image, in bytes, that the Markdown preview downloads: 64 MiB. */
const val PREVIEW_IMAGE_LIMIT: Long = 64L * 1024L * 1024L

/** A failed [RemoteFiles] operation, carrying its typed [error]. */
class RemoteFilesException(val error: RemoteFilesError) : Exception(
    when (error) {
        RemoteFilesError.NotFound -> "No such file or folder"
        RemoteFilesError.PermissionDenied -> "Permission denied"
        RemoteFilesError.Conflict -> "The file changed on the Machine"
        is RemoteFilesError.Disconnected -> "Disconnected${error.detail?.let { ": $it" }.orEmpty()}"
        is RemoteFilesError.Failure -> error.detail ?: "SFTP failure"
        is RemoteFilesError.TooLarge -> "File too large: ${error.size} bytes"
        RemoteFilesError.NotText -> "Not UTF-8 text"
        is RemoteFilesError.HostKeyMismatch -> "Host key changed: ${error.presented.fingerprint}"
    },
)

/**
 * One open file browser on a Machine: one SSH connection, logged in as the Machine's Login user,
 * with the SFTP subsystem open on it. Close it when the owner leaves.
 *
 * Operations throw [RemoteFilesException] with a typed [RemoteFilesError]. The UI reaches Remote
 * files only through this interface; SFTP types never leave `:core`.
 */
interface RemoteFiles {
    /** The Login user's home folder, as an absolute path in the Machine's file namespace. */
    suspend fun home(): String

    /**
     * The entries of [path], folders first, then by the one listing order: the pinned pt-BR
     * collator at primary strength, so case and accents are no difference, with runs of decimal
     * digits of any script compared by value at any length, and exact text breaking ties, so the
     * order is total and stable — the same in tests and on the phone.
     * Hidden entries are omitted unless [showHidden] is true.
     */
    suspend fun list(path: String, showHidden: Boolean = false): List<FileEntry>

    /**
     * The absolute path in the Machine's file namespace that the image [reference] written in the
     * Markdown file at [markdownPath] points to, or null when it must not be fetched.
     *
     * The reference is decoded first: surrounding whitespace and one pair of angle brackets
     * (`<my image.png>`) are removed, then it is percent-decoded once as UTF-8 (`my%20image.png`).
     * Only the decoded text is checked, so an encoded address is refused like a plain one: null
     * for a web address or any other URI scheme, a scheme-relative `//host/path`, a NUL character,
     * or nothing left to name.
     *
     * Otherwise a leading `/` makes it absolute on the Machine and any other reference resolves
     * against the Markdown file's folder; `.` and `..` segments are normalised.
     */
    fun resolveImageReference(markdownPath: String, reference: String): String? =
        resolveImagePath(markdownPath, reference)

    /**
     * Resolves [path] as the owner typed or pasted it, for a jump from [currentFolder]:
     * a path starting with `/` is absolute, one starting with `~` is relative to the Login user's
     * home folder and any other is relative to [currentFolder]. Symbolic links are followed, so
     * the returned entry describes the target. Throws [RemoteFilesException] with
     * [RemoteFilesError.NotFound] for a missing path or broken link and
     * [RemoteFilesError.PermissionDenied] when it cannot be read.
     */
    suspend fun resolve(path: String, currentFolder: String): FileEntry

    /** Resolves an absolute path from a listing verbatim, including spaces at the end of a name. */
    suspend fun resolveListedPath(path: String): FileEntry

    /** The action for [entry], decided by its file extension, case-insensitively. */
    fun openAction(entry: FileEntry): OpenAction

    companion object {
        /**
         * The action for a file named [name], by its extension, case-insensitively — the one rule
         * behind [openAction], usable without an open connection, so what the listing shows never
         * diverges from what a tap does.
         */
        fun openActionForName(name: String): OpenAction = when (RemotePath.extensionOf(name)) {
            "md", "txt" -> OpenAction.EditText
            "png", "jpg", "jpeg", "gif", "webp" -> OpenAction.ViewImage
            "pdf" -> OpenAction.OpenExternally("application/pdf")
            else -> OpenAction.Unsupported
        }
    }

    /**
     * Downloads [path] into [destinationFolder], creating it when needed, and returns the cached
     * file with a name unique to this download.
     *
     * [maxBytes] is the largest file to download. A larger one fails with
     * [RemoteFilesError.TooLarge] and leaves no file, whether its size is known from the server's
     * stat before the transfer or only once the transfer passes the limit.
     *
     * [onProgress] receives the bytes written so far and the file's full size, starting at zero.
     * Cancelling the coroutine stops the transfer, deletes the partial and finished files, and
     * rethrows the cancellation; a failed transfer leaves no file in [destinationFolder] either.
     */
    suspend fun download(
        path: String,
        destinationFolder: File,
        maxBytes: Long = Long.MAX_VALUE,
        onProgress: (DownloadProgress) -> Unit = {},
    ): File

    /**
     * The text of the file at [path], for editing, with its version and line format. Refuses a
     * file above [TEXT_EDIT_LIMIT] bytes ([RemoteFilesError.TooLarge]) and content that is not
     * valid UTF-8 ([RemoteFilesError.NotText]).
     */
    suspend fun readText(path: String): RemoteText

    /**
     * Writes [text], as [RemoteText.text] holds it, to the file at [path] with [format]'s line
     * breaks, and returns the file's new version.
     *
     * Text whose encoded size exceeds [TEXT_EDIT_LIMIT] is refused with [RemoteFilesError.TooLarge]
     * before accessing the Machine. Each save stages the text in its own temporary file in the same
     * folder and preserves the original's group and permission bits before renaming (ADR 0002).
     * If the group cannot be preserved, the save stops before replacing the original. On failure the
     * original is left as it was: either untouched or, if the connection dropped during the
     * rename itself, fully replaced. A symbolic link is saved through to the file it points to.
     *
     * Unless [overwrite] is true, the original's current version is compared with
     * [expectedVersion] under a lock on the Machine that covers the replace. When they differ,
     * the save stops with [RemoteFilesError.Conflict], removes its temporary file and leaves the
     * original untouched. A caller that shows the owner the conflict may retry with [overwrite]
     * true; the retry still uses the lock and checks the original's access permissions.
     */
    suspend fun saveText(
        path: String,
        text: String,
        expectedVersion: FileVersion,
        format: TextFormat,
        overwrite: Boolean = false,
    ): FileVersion

    /** Closes the SFTP channel and the SSH connection. Safe to call more than once. */
    suspend fun close()
}
