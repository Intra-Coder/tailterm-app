package tech.intrador.tailterm.files

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit

/**
 * The images of the open Markdown file's preview: each is downloaded into the cache once, however
 * many times and in however many spellings the text names it, and deleted when the editor closes.
 * Runs on the serial dispatcher of [scope], like the browser that owns it.
 */
internal class FileBrowserPreviewImages(
    private val scope: CoroutineScope,
    private val cacheFolder: File,
    private val cacheReady: Deferred<Unit>?,
    private val connection: () -> RemoteFiles?,
) {
    /** Cached file cleanup must finish even after [scope] is cancelled. */
    private val cleanupScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** The downloads running or done, by the image's path on the Machine. */
    private val downloads = mutableMapOf<String, Deferred<File?>>()
    private val cached = mutableSetOf<File>()

    /** Every download has at least one read waiting, so on a slow network many at once would expire. */
    private val atOnce = Semaphore(4)

    private val mutableProgress = MutableStateFlow<Map<String, DownloadProgress>>(emptyMap())
    val progress = mutableProgress.asStateFlow()

    suspend fun image(markdownPath: String, reference: String): File? {
        val files = connection() ?: return null
        val path = files.resolveImageReference(markdownPath, reference) ?: return null
        // Registered before anything suspends, so a second reference always finds the first.
        return downloads.getOrPut(path) {
            scope.async {
                val file = if (isPreviewable(files, path)) atOnce.withPermit { download(files, path) } else null
                // A failure is not kept, even when nobody waits for it any more: asking again, as
                // after a reconnect, tries again.
                if (file == null && downloads[path] === coroutineContext[Job]) downloads.remove(path)
                file
            }
        }.await()
    }

    /**
     * Whether [path] is a file the image viewer would open, by its name's extension, no larger
     * than [PREVIEW_IMAGE_LIMIT]. A device such as `/dev/zero` reads as a file of no size over
     * SFTP: the extension keeps it out, and the download enforces the limit again on the bytes
     * it actually reads.
     */
    private suspend fun isPreviewable(files: RemoteFiles, path: String): Boolean {
        val entry = try {
            files.resolve(path, "/")
        } catch (_: RemoteFilesException) {
            return false
        }
        return entry.kind == FileKind.FILE && files.openAction(entry) == OpenAction.ViewImage &&
            entry.size <= PREVIEW_IMAGE_LIMIT
    }

    private suspend fun download(files: RemoteFiles, path: String): File? = try {
        cacheReady?.await()
        files.download(path, cacheFolder, maxBytes = PREVIEW_IMAGE_LIMIT) { progress ->
            // Reported on the download's own dispatcher; a late report must not outlive the download.
            scope.launch {
                if (downloads[path]?.isActive == true) mutableProgress.update { it + (path to progress) }
            }
        }.also { cached += it }
    } catch (_: RemoteFilesException) {
        null
    } finally {
        mutableProgress.update { it - path }
    }

    /** Cancels the downloads still running; the finished ones stay for the preview's next showing. */
    fun cancelRunning() {
        val running = downloads.filterValues { !it.isCompleted }
        running.forEach { (path, download) ->
            downloads.remove(path)
            download.cancel()
        }
    }

    /** Cancels every download and deletes the images already cached. */
    fun clear() {
        cancelRunning()
        downloads.clear()
        val files = cached.toList()
        cached.clear()
        if (files.isNotEmpty()) cleanupScope.launch { files.forEach { it.delete() } }
    }
}
