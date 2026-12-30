package tech.intrador.tailterm.files

import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/**
 * The browser's one download into the cache, for the image viewer or another app: running,
 * ready or failed. [action] is the [OpenAction.ViewImage] or [OpenAction.OpenExternally] that
 * started it. Starting another download, leaving or a host-key mismatch ends it.
 */
sealed interface FileDownload {
    val entry: FileEntry
    val action: OpenAction

    /** The download is running; [progress] reaches the full size before [Ready]. */
    data class Running(
        override val entry: FileEntry,
        override val action: OpenAction,
        val progress: DownloadProgress,
    ) : FileDownload

    /** The [cached] copy is complete. */
    data class Ready(
        override val entry: FileEntry,
        override val action: OpenAction,
        val cached: File,
    ) : FileDownload

    /** The download failed with [error]; retrying downloads the same file. */
    data class Failed(
        override val entry: FileEntry,
        override val action: OpenAction,
        val error: RemoteFilesError,
    ) : FileDownload
}

/**
 * The downloads of one File browser visit, one at a time: downloads the exact path the owner
 * opened, reports progress on the browser's state, and owns the cached copy's lifetime. A
 * completed image is deleted when its download ends; a file for another app stays until the app next
 * starts, since the receiving app reads it after the hand-off.
 */
internal class FileBrowserDownloads(
    private val scope: CoroutineScope,
    private val cacheFolder: File,
    private val cacheReady: Deferred<Unit>?,
    private val current: () -> FileDownload?,
    private val show: (FileDownload?) -> Unit,
    private val connection: () -> RemoteFiles?,
    private val noConnectionError: () -> RemoteFilesError,
    private val reconnect: () -> Unit,
    private val onMismatch: (RemoteFiles, RemoteFilesError.HostKeyMismatch) -> Boolean,
) {
    /** Cached file cleanup must finish even after [scope] is cancelled. */
    private val cleanupScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null

    /** Counts downloads, so a late progress or completion of an ended one is ignored. */
    private var generation = 0

    /** The download to start again once the reconnect its own retry started reports back. */
    private var waitingToRetry: Pair<FileEntry, OpenAction>? = null

    /** The file a retry is waiting to download again, for naming an access failure on the way. */
    fun pendingTarget(): FileBrowserTarget? = waitingToRetry?.first?.path?.let {
        FileBrowserTarget(it, FileBrowserTargetKind.FILE)
    }

    fun start(entry: FileEntry, action: OpenAction) {
        end()
        begin(entry, action)
    }

    /** Starts the transfer of [entry]; a download being replaced must have been ended already. */
    private fun begin(entry: FileEntry, action: OpenAction) {
        val gen = ++generation
        val files = connection()
        if (files == null) {
            show(FileDownload.Failed(entry, action, noConnectionError()))
            return
        }
        show(FileDownload.Running(entry, action, DownloadProgress(0, entry.size)))
        job = scope.launch {
            try {
                // The cache is being emptied on a background thread at app start.
                cacheReady?.await()
                val cached = files.download(entry.path, cacheFolder) { progress ->
                    // The download reports on its IO dispatcher. State belongs to the browser's
                    // serial dispatcher: a cancelled download's late progress must not resurrect it.
                    scope.launch {
                        val shown = current()
                        if (gen == generation && shown is FileDownload.Running && shown.entry == entry) {
                            show(shown.copy(progress = progress))
                        }
                    }
                }
                if (gen == generation && current() is FileDownload.Running) {
                    show(FileDownload.Ready(entry, action, cached))
                } else {
                    // Ended or superseded after the transfer completed: the copy is not handed out.
                    cleanupScope.launch { cached.delete() }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (failure: RemoteFilesException) {
                ensureActive()
                val error = failure.error
                if (error is RemoteFilesError.HostKeyMismatch) {
                    // The browser ends the visit on a mismatch of its own connection. When this
                    // connection is already stale, the download is still over: show the failure.
                    if (!onMismatch(files, error) && gen == generation && current() is FileDownload.Running) {
                        show(FileDownload.Failed(entry, action, RemoteFilesError.Disconnected()))
                    }
                } else if (gen == generation && current() is FileDownload.Running) {
                    show(FileDownload.Failed(entry, action, error))
                }
            }
        }
    }

    /**
     * Downloads the failed file again: the same entry and action, never a refreshed target. On a
     * dropped connection the browser reconnects first and the download restarts on the new one.
     */
    fun retry() {
        val failed = current() as? FileDownload.Failed ?: return
        if (failed.error is RemoteFilesError.Disconnected) {
            // The connection is gone; the same RemoteFiles cannot download again. Progress shows
            // while the browser reconnects; finishReconnect starts or fails the download.
            waitingToRetry = failed.entry to failed.action
            show(FileDownload.Running(failed.entry, failed.action, DownloadProgress(0, failed.entry.size)))
            reconnect()
        } else {
            start(failed.entry, failed.action)
        }
    }

    /**
     * The browser's connect ended, for a retry waiting on it. The same download continues: its
     * Running state stays on screen through the reconnect instead of blinking out and back.
     */
    fun finishReconnect(files: RemoteFiles?) {
        val retry = waitingToRetry ?: return
        waitingToRetry = null
        if (files != null) {
            begin(retry.first, retry.second)
        } else {
            end()
            show(FileDownload.Failed(retry.first, retry.second, noConnectionError()))
        }
    }

    /**
     * Ends the download shown, cancelling a running transfer. The state clears only after the
     * transfer has unwound: [RemoteFiles.download] deletes the partial or finished copy before
     * the cancellation completes, so a cleared download never leaves a file in the cache folder.
     * A repeat end while the transfer unwinds is a no-op: clearing early would hide the download
     * with its copy still on disk.
     */
    fun end() {
        waitingToRetry = null
        val shown = current() ?: return
        val running = job
        if (shown is FileDownload.Running && running != null && !running.isCompleted) {
            // A cancelled transfer is already unwinding: the first end owns the clear.
            if (running.isCancelled) return
            val gen = ++generation
            running.cancel()
            scope.launch {
                running.join()
                if (gen == generation && current() == shown) show(null)
            }
            return
        }
        // Nothing unwinds: a ready or failed file, or a retry still waiting for its reconnect.
        job = null
        ++generation
        show(null)
        if (shown is FileDownload.Ready && shown.action == OpenAction.ViewImage) {
            val cached = shown.cached
            cleanupScope.launch { cached.delete() }
        }
    }
}
