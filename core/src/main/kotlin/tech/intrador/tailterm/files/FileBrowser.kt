package tech.intrador.tailterm.files

import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineRecords
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.HostKey

sealed interface FileBrowserEvent {
    data object Start : FileBrowserEvent
    data class Open(val entry: FileEntry) : FileBrowserEvent
    data class JumpTo(val path: String) : FileBrowserEvent
    data class GoTo(val path: String) : FileBrowserEvent

    /** Opens the path entry, prefilled with the current path; a no-op while it is open. */
    data object OpenPathEntry : FileBrowserEvent

    /** Dismisses the path entry, abandoning a typed path it errored on; false when it is closed. */
    data object DismissPathEntry : FileBrowserEvent
    /** Back along the visit history; false once back where the visit started, so the visit can end. */
    data object Back : FileBrowserEvent
    data object ToggleHidden : FileBrowserEvent
    data object Refresh : FileBrowserEvent
    data object RetryListing : FileBrowserEvent
    data class RememberScroll(val path: String, val position: FolderScrollPosition) : FileBrowserEvent
    data object AcceptHostKey : FileBrowserEvent
    data object DeclineHostKey : FileBrowserEvent
    data object ApprovalOpened : FileBrowserEvent
    data object CancelApproval : FileBrowserEvent
    data object Reconnect : FileBrowserEvent

    /** Ends the download, including an Approval wait for its retry. */
    data object CancelDownload : FileBrowserEvent

    /** Downloads the failed file again: the same entry, on the same or a fresh connection. */
    data object RetryDownload : FileBrowserEvent
    data object Close : FileBrowserEvent
    data class Editor(val event: EditorEvent) : FileBrowserEvent
    data object DismissEditorOpenRefusal : FileBrowserEvent
}

/** The Approval the login waits for, and whether it has already opened in the browser. */
data class FilesApproval(val url: String, val browserOpened: Boolean = false)

/** Why the File browser has no connection. */
sealed interface FilesAccessProblem {
    data class Login(val reason: CloseReason) : FilesAccessProblem
    data object SftpUnavailable : FilesAccessProblem
}

enum class FileBrowserTargetKind { FOLDER, PATH, FILE, LINK }

data class FileBrowserTarget(val path: String, val kind: FileBrowserTargetKind)

data class FileBrowserFailure(val target: FileBrowserTarget, val error: RemoteFilesError)

/** A listing position supplied by the UI; the browser only stores and returns it. */
data class FolderScrollPosition(val index: Int, val offset: Int)

/**
 * One segment of the breadcrumb: its folder's [label] and full [path]. Only the folder on
 * screen — the last segment — is [current]; it is drawn as "here" and a tap reloads it, while
 * every segment above it is a tap that climbs back up.
 */
data class BreadcrumbSegment(val label: String, val path: String, val current: Boolean)

/**
 * The on-demand path entry while it is open. [prefilledPath] is the current path at the moment
 * it opened; the UI pre-fills the field with it, selected, and keeps the owner's typing. A typed
 * path's error belongs to the entry: a successful jump closes it, a failed one leaves it open
 * with its error, and any navigation to another folder closes it too, while a reload of the same
 * folder never disturbs it. Dismissing it abandons a jump still in flight.
 */
data class PathEntryState(val prefilledPath: String)

data class FileBrowserState(
    val machine: Machine,
    val path: String = "",
    val entries: List<FileEntry> = emptyList(),
    /** The breadcrumb of the folder on screen, empty until the first listing lands. */
    val breadcrumbs: List<BreadcrumbSegment> = emptyList(),
    /** The open path entry; null while the owner has not asked for it or a jump closed it. */
    val pathEntry: PathEntryState? = null,
    val showHidden: Boolean = false,
    val loading: Boolean = false,
    val connecting: Boolean = false,
    val refreshing: Boolean = false,
    val accessProblem: FilesAccessProblem? = null,
    val hostKeyToConfirm: HostKey? = null,
    val approval: FilesApproval? = null,
    val listingFailure: FileBrowserFailure? = null,
    /** The operation that could not continue because of the access problem. */
    val accessTarget: FileBrowserTarget? = null,
    val scrollPosition: FolderScrollPosition? = null,
    val editor: EditorState? = null,
    val editorOpenRefusal: EditorOpenRefusal? = null,
    /** The one download of this visit, when the owner opened an image or a file for another app. */
    val download: FileDownload? = null,
    /**
     * Whether [FileBrowserEvent.Back] would end the visit rather than cancel the download, close
     * the path entry or retrace a step, known before it is dispatched so a predictive back
     * gesture can preview where it leads. The browser sets it; a value passed in is replaced.
     */
    val backLeavesVisit: Boolean = true,
)

/**
 * One visit to a Machine's File browser. Call from the serial dispatcher of [scope], which
 * also runs the state changes and file handoffs. Dispatch [FileBrowserEvent.Close] when the
 * visit ends; cleanup can finish after [scope] is cancelled.
 */
class FileBrowser(
    private val connector: RemoteFilesConnector,
    machine: Machine,
    private val scope: CoroutineScope,
    private val onOpenFile: (FileEntry, OpenAction) -> Unit = { _, _ -> },
    private val onConnected: () -> Unit = {},
    /** The visit's private download cache folder; downloads stay in the browser once it is given. */
    downloadCache: File? = null,
    /** Completes once the cache left by a previous run has been emptied; downloads wait for it. */
    downloadCacheReady: Deferred<Unit>? = null,
    /** Where the editor's unsaved text waits for the owner to come back. */
    drafts: EditorDraftStore = InMemoryEditorDraftStore(),
    /** Keeps this visit from storing drafts of a Machine removed meanwhile; shared with the Machine directory. */
    records: MachineRecords = MachineRecords(),
) {
    private val mutableState = MutableStateFlow(FileBrowserState(machine))
    val state = mutableState.asStateFlow()
    private var current: FileBrowserState
        get() = mutableState.value
        // Every history change is followed by a state change, so the flag stays current.
        set(value) { mutableState.value = value.copy(backLeavesVisit = backLeaves(value)) }

    private var remoteFiles: RemoteFiles? = null

    private val closeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val operationLock = Mutex()
    private var closeJob: Job? = null
    private var operationJob: Job? = null
    private var started = false
    private var opening: Any? = null
    private var hostKeyAnswer: CompletableDeferred<Boolean>? = null
    private var failedRequest: ListingRequest? = null

    /**
     * The typed path in flight and the operation running it, whether a jump or the reconnect of
     * its retry; dismissing the path entry abandons exactly that request.
     */
    private var typedRequest: ListingRequest? = null
    private var typedOperation: Job? = null

    /** What the connection being opened lists once it is open; null lists the home folder. */
    private var connectRequest: ListingRequest? = null
    private val scrollPositions = mutableMapOf<String, FolderScrollPosition>()
    private val editor = FileBrowserEditor(
        scope = scope,
        current = { current.editor },
        show = {
            val closed = current.editor != null && it == null
            current = current.copy(editor = it)
            if (closed) previewImages?.clear()
        },
        connection = { remoteFiles },
        noConnectionError = ::noConnectionError,
        reconnect = { dispatch(FileBrowserEvent.Reconnect) },
        onMismatch = ::hostKeyMismatch,
        drafts = FileBrowserDrafts(scope, records.draftsFor(machine, drafts), machine.name),
    )

    /**
     * The folders the owner came from, oldest first; Back aims at the newest one and lists it.
     * Only folder navigation that actually completes pushes the folder it left, so a failed,
     * cancelled or superseded navigation — and any reload of the same folder — never becomes
     * a step. For the same reason the step is consumed only when the Back listing completes.
     */
    private val history = ArrayDeque<String>()

    /** Whether Back ends the visit: no download to cancel, no path entry to close, no step to retrace. */
    private fun backLeaves(state: FileBrowserState): Boolean =
        state.download == null && state.pathEntry == null && history.isEmpty()

    /** The visit's downloads, null when the visit has no cache to download into. */
    private val downloads = downloadCache?.let { cache ->
        FileBrowserDownloads(
            scope = scope,
            cacheFolder = cache,
            cacheReady = downloadCacheReady,
            current = { current.download },
            show = { download -> current = current.copy(download = download) },
            connection = { remoteFiles },
            noConnectionError = ::noConnectionError,
            reconnect = { reconnect(null) },
            onMismatch = ::hostKeyMismatchOnDownload,
        )
    }

    /** The Markdown preview's images, null when the visit has no cache to download into. */
    private val previewImages = downloadCache?.let { cache ->
        FileBrowserPreviewImages(scope, cache, downloadCacheReady, connection = { remoteFiles })
    }

    /** How far each preview image still on its way has come, by [previewImagePath]. */
    val previewImageProgress: StateFlow<Map<String, DownloadProgress>> =
        previewImages?.progress ?: MutableStateFlow(emptyMap())

    /** The path on the Machine of the image [reference] in the open Markdown file; null when it is not one to fetch. */
    fun previewImagePath(reference: String): String? =
        current.editor?.let { remoteFiles?.resolveImageReference(it.entry.path, reference) }

    /**
     * The cached copy of the image [reference] in the open Markdown file, downloaded once for
     * every place and spelling that names it. Null when the reference is a web address or another
     * scheme, is not a file the image viewer would open, is larger than [PREVIEW_IMAGE_LIMIT], is
     * missing or cannot be read; asking again tries again. The copy lasts until the editor closes.
     */
    suspend fun previewImage(reference: String): File? {
        val markdownPath = current.editor?.entry?.path ?: return null
        return previewImages?.image(markdownPath, reference)
    }

    /** Captures the destination and how it was requested, independently of the connection. */
    private class ListingRequest(
        val target: FileBrowserTarget,
        val refreshing: Boolean = false,
        val read: suspend RemoteFiles.() -> Unit,
    )

    /** Returns false when the event cannot be handled in the current state. */
    fun dispatch(event: FileBrowserEvent): Boolean {
        when (event) {
            FileBrowserEvent.Start -> if (!started) connect()
            is FileBrowserEvent.Open -> open(event.entry)
            is FileBrowserEvent.JumpTo -> when {
                event.path.isBlank() -> Unit
                // The untouched prefill names the folder on screen exactly; resolving it as typed
                // input would trim it and could land on a sibling, so it just closes the entry.
                current.pathEntry?.prefilledPath == event.path && event.path == current.path -> dismissPathEntry()
                else -> openResolved(event.path)
            }
            is FileBrowserEvent.GoTo -> load(event.path)
            FileBrowserEvent.OpenPathEntry -> {
                // Opening again is not a new entry: a fresh prefill would drop the owner's typing.
                if (current.pathEntry == null) {
                    current = current.copy(pathEntry = PathEntryState(prefilledPath = current.path))
                }
            }
            FileBrowserEvent.DismissPathEntry -> {
                if (current.pathEntry == null) return false
                dismissPathEntry()
            }
            FileBrowserEvent.Back -> {
                if (backLeaves(current)) return false
                // Back during a download cancels it, like the cancel control, even while a retry
                // waits on an Approval that covers it: it neither retraces nor reconnects.
                if (current.download != null) return dispatch(FileBrowserEvent.CancelDownload)
                // Back closes the entry next, as it closes a dialog, without touching the visit.
                if (current.pathEntry != null) {
                    dismissPathEntry()
                    return true
                }
                val step = history.last()
                if (remoteFiles != null) {
                    load(step, pushPrevious = false, popsBackStep = true)
                } else if ((current.accessProblem as? FilesAccessProblem.Login)?.reason is CloseReason.HostKeyMismatch) {
                    // A host key mismatch is never retried silently, not even by Back: the visit
                    // stays on the warning, which only the owner's close control or Back at the
                    // start of the visit leaves.
                    return true
                } else {
                    // Without a connection there is nowhere to list, but the step exists and the
                    // visit must not end: Back re-aims the reconnection at it. The pop still
                    // commits only when the listing does.
                    reconnect(folderRequest(step, popsBackStep = true))
                }
            }
            FileBrowserEvent.ToggleHidden -> {
                if (remoteFiles == null) return false
                current = current.copy(showHidden = !current.showHidden)
                load(current.path, pushPrevious = false)
            }
            FileBrowserEvent.Refresh -> load(current.path, refreshing = true, pushPrevious = false)
            FileBrowserEvent.RetryListing -> {
                val failure = current.listingFailure ?: return false
                val request = failedRequest ?: return false
                if (failure.error is RemoteFilesError.Disconnected) reconnect(request) else browse(request)
            }
            is FileBrowserEvent.RememberScroll -> {
                if (!started || event.path.isEmpty()) return false
                scrollPositions[event.path] = event.position
                if (event.path == current.path) current = current.copy(scrollPosition = event.position)
            }
            FileBrowserEvent.AcceptHostKey -> answerHostKey(true)
            FileBrowserEvent.DeclineHostKey -> answerHostKey(false)
            FileBrowserEvent.ApprovalOpened -> current.approval?.let {
                current = current.copy(approval = it.copy(browserOpened = true))
            }
            FileBrowserEvent.CancelApproval -> {
                if (current.approval == null) return false
                cancelApprovalWait()
                downloads?.finishReconnect(null)
                editor.finishReconnect(null)
            }
            FileBrowserEvent.Reconnect -> {
                if (noConnectionError() is RemoteFilesError.HostKeyMismatch) return false
                reconnect(failedRequest.takeIf { current.editor == null && current.accessProblem != null })
            }
            FileBrowserEvent.CancelDownload -> {
                val downloads = this.downloads ?: return false
                if (current.download == null) return false
                if (current.approval != null && downloads.pendingTarget() != null) {
                    cancelApprovalWait()
                }
                downloads.end()
            }
            FileBrowserEvent.RetryDownload -> {
                val downloads = this.downloads ?: return false
                if (current.download !is FileDownload.Failed) return false
                downloads.retry()
            }
            FileBrowserEvent.Close -> {
                started = false
                cancelOperation()
                editor.close()
                downloads?.end()
                closeConnection()
                failedRequest = null
                history.clear()
                scrollPositions.clear()
                current = current.copy(
                    loading = false,
                    connecting = false,
                    refreshing = false,
                    listingFailure = null,
                    accessTarget = null,
                    scrollPosition = null,
                    pathEntry = null,
                    editorOpenRefusal = null,
                )
            }
            is FileBrowserEvent.Editor -> {
                val wasPreviewing = current.editor?.previewing == true
                val handled = editor.dispatch(event.event)
                if (wasPreviewing && current.editor?.previewing == false) previewImages?.cancelRunning()
                return handled
            }
            FileBrowserEvent.DismissEditorOpenRefusal -> current = current.copy(editorOpenRefusal = null)
        }
        return true
    }

    /** An editor or download can report a mismatch only on the connection it used. */
    fun hostKeyMismatch(files: RemoteFiles, error: RemoteFilesError.HostKeyMismatch): Boolean {
        if (remoteFiles !== files) return false
        endOnMismatch(error)
        return true
    }

    /** A download interrupted by a mismatch names its own file, like an interrupted listing does. */
    private fun hostKeyMismatchOnDownload(files: RemoteFiles, error: RemoteFilesError.HostKeyMismatch): Boolean {
        if (remoteFiles !== files) return false
        val target = current.download?.entry?.path?.let { FileBrowserTarget(it, FileBrowserTargetKind.FILE) }
        endOnMismatch(error, target)
        return true
    }

    private fun endOnMismatch(error: RemoteFilesError.HostKeyMismatch, target: FileBrowserTarget? = null) {
        cancelOperation()
        downloads?.end()
        closeConnection()
        failedRequest = null
        current = current.copy(
            loading = false,
            connecting = false,
            refreshing = false,
            listingFailure = null,
            pathEntry = null,
            accessTarget = target,
            accessProblem = FilesAccessProblem.Login(CloseReason.HostKeyMismatch(error.presented)),
        )
        editor.noteMismatch(error)
    }

    /** Why the editor can no longer use the connection. */
    private fun noConnectionError(): RemoteFilesError {
        val reason = (current.accessProblem as? FilesAccessProblem.Login)?.reason
        return if (reason is CloseReason.HostKeyMismatch) RemoteFilesError.HostKeyMismatch(reason.presented)
        else RemoteFilesError.Disconnected()
    }

    private fun reconnect(request: ListingRequest?) {
        cancelOperation()
        closeConnection()
        connect(request ?: current.path.takeIf(String::isNotEmpty)?.let { folderRequest(it) })
    }

    private fun connect(request: ListingRequest? = null) {
        started = true
        val attempt = Any()
        opening = attempt
        failedRequest = request
        connectRequest = request
        val loading = current.copy(
            loading = true,
            connecting = true,
            refreshing = false,
            accessProblem = null,
            listingFailure = null,
            accessTarget = null,
        )
        startOperation(loading) {
            closeJob?.join()
            val result = connector.open(
                current.machine,
                hostKeyAccess = HostKeyAccess.Confirm { key -> askOwner(attempt, key) },
                approvalAccess = ApprovalAccess.Wait { url ->
                    scope.launch {
                        if (opening === attempt) current = current.copy(approval = FilesApproval(url))
                    }
                },
            )
            if (!isActive) {
                if (result is RemoteFilesOpenResult.Opened) {
                    withContext(NonCancellable) { result.files.close() }
                }
                return@startOperation
            }
            opening = null
            remoteFiles = (result as? RemoteFilesOpenResult.Opened)?.files
            current = current.copy(connecting = false, approval = null, hostKeyToConfirm = null)
            ensureActive()
            when (result) {
                is RemoteFilesOpenResult.Opened -> {
                    editor.finishReconnect(result.files)
                    failedRequest = null
                    // Read only now: dismissing the path entry meanwhile retargets an abandoned jump.
                    runListing(result.files, connectRequest ?: folderRequest(""))
                    ensureActive()
                    downloads?.finishReconnect(result.files)
                    onConnected()
                }
                is RemoteFilesOpenResult.Failed -> accessFailed(FilesAccessProblem.Login(result.reason))
                RemoteFilesOpenResult.SftpUnavailable -> accessFailed(FilesAccessProblem.SftpUnavailable)
            }
        }
        trackTyped(request)
    }

    private fun accessFailed(problem: FilesAccessProblem) {
        val reason = (problem as? FilesAccessProblem.Login)?.reason
        // A retry waiting on this reconnect names its own file as the interrupted operation,
        // not the folder the reconnect would have listed.
        val target = downloads?.pendingTarget() ?: failedRequest?.target
        if (reason is CloseReason.HostKeyMismatch) {
            // The download cannot be retried against a machine that may not be the owner's:
            // the download ends here, without a failure or a retry of its own, so the host-key
            // warning is what the owner sees and acts on.
            downloads?.end()
        }
        current = current.copy(loading = false, accessProblem = problem, accessTarget = target)
        if (reason is CloseReason.HostKeyMismatch) {
            editor.noteMismatch(RemoteFilesError.HostKeyMismatch(reason.presented))
        } else {
            editor.finishReconnect(null)
        }
        // Any other access problem is recoverable from the browser's own control (Ligar, Tentar
        // de novo): a retry waiting on this reconnect stays pending for the same file, and the
        // reconnect that control starts downloads it. Cancel, Back and leaving still end it.
    }

    private fun cancelApprovalWait() {
        cancelOperation()
        // Keep the listing on screen and let the owner reconnect explicitly.
        listingFailed(failedRequest ?: folderRequest(current.path), RemoteFilesError.Disconnected())
    }

    private fun cancelOperation() {
        opening = null
        val previous = operationJob
        operationJob = null
        val answer = hostKeyAnswer
        hostKeyAnswer = null
        previous?.cancel()
        answer?.complete(false)
        current = current.copy(approval = null, hostKeyToConfirm = null)
    }

    private fun closeConnection() {
        val files = remoteFiles ?: return
        remoteFiles = null
        closeJob = closeScope.launch { files.close() }
    }

    private fun answerHostKey(accept: Boolean) {
        current = current.copy(hostKeyToConfirm = null)
        hostKeyAnswer?.complete(accept)
    }

    private suspend fun askOwner(attempt: Any, key: HostKey): Boolean = withContext(scope.coroutineContext.minusKey(Job)) {
        if (opening !== attempt) return@withContext false
        val answer = CompletableDeferred<Boolean>()
        hostKeyAnswer = answer
        current = current.copy(hostKeyToConfirm = key)
        try {
            answer.await()
        } finally {
            if (hostKeyAnswer === answer) {
                hostKeyAnswer = null
                current = current.copy(hostKeyToConfirm = null)
            }
        }
    }

    private fun open(entry: FileEntry) {
        when (entry.kind) {
            FileKind.FOLDER -> load(entry.path)
            FileKind.LINK -> openResolved(entry.path, listedEntry = entry)
            FileKind.FILE -> {
                val files = remoteFiles ?: return
                if (entry.size > TEXT_EDIT_LIMIT && files.openAction(entry) == OpenAction.EditText) {
                    cancelOperation()
                    failedRequest = null
                    refuseEditorOpen(entry, entry.size)
                } else {
                    openResolved(entry.path, listedEntry = entry)
                }
            }
        }
    }

    private fun openResolved(path: String, listedEntry: FileEntry? = null) {
        val kind = when (listedEntry?.targetKind ?: listedEntry?.kind) {
            FileKind.FOLDER -> FileBrowserTargetKind.FOLDER
            FileKind.FILE -> FileBrowserTargetKind.FILE
            FileKind.LINK -> FileBrowserTargetKind.LINK
            null -> FileBrowserTargetKind.PATH
        }
        val base = current.path
        browse(ListingRequest(FileBrowserTarget(path, kind)) {
            val target = if (listedEntry == null) resolve(path, base) else resolveListedPath(path)
            currentCoroutineContext().ensureActive()
            if (target.kind == FileKind.FOLDER) {
                list(this, target.path, pushPrevious = true, typedJump = listedEntry == null)
            } else {
                // A successful typed jump closes its entry — even when it lands on a file: the
                // entry's work is done, and the file's surface takes over from here.
                val pathEntry = if (listedEntry == null) null else current.pathEntry
                current = current.copy(
                    loading = false,
                    refreshing = false,
                    listingFailure = null,
                    pathEntry = pathEntry,
                )
                val action = openAction(target)
                // Read and save through the link, but describe the target if it cannot be opened.
                val entry = if (listedEntry != null && action != OpenAction.Unsupported) target.copy(path = path) else target
                openFile(entry, action, listedEntry)
            }
        })
    }

    private fun openFile(entry: FileEntry, action: OpenAction, listedEntry: FileEntry?) {
        val downloads = this.downloads
        when {
            downloads != null && (action == OpenAction.ViewImage || action is OpenAction.OpenExternally) ->
                downloads.start(entry, action)
            action != OpenAction.EditText -> onOpenFile(entry, action)
            listedEntry != null && listedEntry.size > TEXT_EDIT_LIMIT -> refuseEditorOpen(entry, listedEntry.size)
            else -> remoteFiles?.let { editor.open(it, entry) }
        }
    }

    private fun refuseEditorOpen(entry: FileEntry, size: Long) {
        current = current.copy(
            loading = false,
            refreshing = false,
            listingFailure = null,
            editorOpenRefusal = EditorOpenRefusal(entry, RemoteFilesError.TooLarge(size)),
        )
    }

    private fun load(path: String, refreshing: Boolean = false, pushPrevious: Boolean = true, popsBackStep: Boolean = false) {
        browse(folderRequest(path, refreshing, pushPrevious, popsBackStep))
    }

    /**
     * Closes the path entry, abandoning the jump it was typing. A typed path's failure goes with
     * it — the error cannot outlive the entry it belongs to, not even as a banner — and with the
     * failure gone there is nothing left for a retry.
     */
    private fun dismissPathEntry() {
        // A jump still in flight is abandoned with its entry: it neither navigates nor lands an
        // error later, so nothing reopens the entry behind the owner's back.
        val typed = typedRequest
        val operation = typedOperation
        typedRequest = null
        typedOperation = null
        if (typed != null && operation != null && operation === operationJob && operation.isActive) {
            if (opening != null && connectRequest === typed) {
                // The connection is still opening and is needed anyway: it goes on, for the folder
                // on screen, and an access problem or cancelled Approval names that folder.
                val here = current.path.takeIf(String::isNotEmpty)?.let { folderRequest(it) }
                connectRequest = here
                failedRequest = here
            } else {
                // The open connection stays for the next operation.
                cancelOperation()
                current = current.copy(loading = false, refreshing = false)
            }
        }
        // A typed path saved for a retry is abandoned too, whether its listing failed or the
        // connection for it did: a later Reconnect reopens the folder on screen, never the path.
        // Errors about folders and files, and the access problem itself, stay as they are.
        if (failedRequest?.target?.kind == FileBrowserTargetKind.PATH) failedRequest = null
        val here = current.path.takeIf(String::isNotEmpty)?.let { FileBrowserTarget(it, FileBrowserTargetKind.FOLDER) }
        current = current.copy(
            pathEntry = null,
            listingFailure = current.listingFailure?.takeUnless { it.target.kind == FileBrowserTargetKind.PATH },
            accessTarget = current.accessTarget?.let { if (it.kind == FileBrowserTargetKind.PATH) here else it },
        )
    }

    private fun folderRequest(
        path: String,
        refreshing: Boolean = false,
        pushPrevious: Boolean = false,
        popsBackStep: Boolean = false,
    ): ListingRequest = ListingRequest(
        target = FileBrowserTarget(path.ifEmpty { "~" }, FileBrowserTargetKind.FOLDER),
        refreshing = refreshing,
    ) {
        val folder = path.ifEmpty { home() }
        if (path.isEmpty()) runListing(this, folderRequest(folder, refreshing, pushPrevious, popsBackStep))
        else list(this, folder, pushPrevious, popsBackStep)
    }

    private fun trackTyped(request: ListingRequest?) {
        val typed = request?.takeIf { it.target.kind == FileBrowserTargetKind.PATH }
        typedRequest = typed
        typedOperation = operationJob.takeIf { typed != null }
    }

    private fun browse(request: ListingRequest) {
        val files = remoteFiles ?: return
        failedRequest = null
        val loading = current.copy(loading = !request.refreshing, refreshing = request.refreshing, listingFailure = null)
        startOperation(loading) { runListing(files, request) }
        trackTyped(request)
    }

    private suspend fun runListing(files: RemoteFiles, request: ListingRequest) {
        try {
            request.read(files)
        } catch (failure: RemoteFilesException) {
            // A failure already queued on this dispatcher can outlive cancellation.
            currentCoroutineContext().ensureActive()
            listingFailed(request, failure.error)
        }
    }

    private fun startOperation(loading: FileBrowserState, read: suspend CoroutineScope.() -> Unit) {
        val previous = operationJob
        val next = scope.launch(start = CoroutineStart.LAZY) {
            // Replacement work waits even if several requests are cancelled during SSH cleanup.
            operationLock.withLock {
                ensureActive()
                read()
            }
        }
        operationJob = next
        previous?.cancel()
        current = loading
        next.start()
    }

    /**
     * Whether the listing succeeded or failed (except for a mismatch), a reconnect can use SFTP.
     * With [pushPrevious], the folder the owner leaves becomes a step of the visit history: it
     * lands only here, where the navigation actually completes, never on the first listing, a
     * reload of the same folder, or a navigation Back makes. With [popsBackStep] — a Back, whose
     * request aims at the newest step — the step is consumed only now that the owner arrives;
     * a failed, cancelled or superseded Back consumes nothing and can be retried as itself.
     */
    private suspend fun list(
        files: RemoteFiles,
        path: String,
        pushPrevious: Boolean = false,
        popsBackStep: Boolean = false,
        typedJump: Boolean = false,
    ) {
        currentCoroutineContext().ensureActive()
        val entries = files.list(path, current.showHidden)
        currentCoroutineContext().ensureActive()
        val previous = current.path
        if (pushPrevious && previous.isNotEmpty() && previous != path) history.addLast(previous)
        // The newest step is still the target: nothing about this Back changed since dispatch
        // (a superseding navigation cancels the operation before it can commit here).
        if (popsBackStep && history.lastOrNull() == path) history.removeLast()
        // The entry closes on any navigation to another folder — its prefill is of where the
        // owner no longer is — and on the jump it typed even when that lands where it started.
        val pathEntry = current.pathEntry?.takeIf { !typedJump && it.prefilledPath == path }
        current = current.copy(
            path = path,
            entries = entries,
            breadcrumbs = breadcrumbSegments(path),
            loading = false,
            refreshing = false,
            listingFailure = null,
            pathEntry = pathEntry,
            scrollPosition = scrollPositions[path],
        )
    }

    /**
     * The breadcrumb of [path]: the root, then every folder down to the one on screen, which
     * alone is current. The root's label is its own path, so a crumb always names its folder.
     */
    private fun breadcrumbSegments(path: String): List<BreadcrumbSegment> {
        val segments = mutableListOf(BreadcrumbSegment(label = "/", path = "/", current = false))
        if (RemotePath.isRoot(path)) return segments.map { it.copy(current = true) }
        var currentPath = ""
        for (segment in path.trim('/').split('/')) {
            if (segment.isEmpty()) continue
            currentPath += "/$segment"
            segments += BreadcrumbSegment(label = segment, path = currentPath, current = false)
        }
        return segments.mapIndexed { index, crumb -> crumb.copy(current = index == segments.lastIndex) }
    }

    private fun listingFailed(request: ListingRequest, error: RemoteFilesError) {
        if (error is RemoteFilesError.HostKeyMismatch) {
            endOnMismatch(error, request.target)
        } else {
            // Keep the current folder and listing on screen.
            failedRequest = request
            // A typed path's error belongs to the open entry the jump came from, which stays
            // open with it; dismissing the entry abandons its jump, so the entry never reopens.
            current = current.copy(
                loading = false,
                connecting = false,
                refreshing = false,
                listingFailure = FileBrowserFailure(request.target, error),
            )
        }
    }
}
