package tech.intrador.tailterm.files

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.viewModelScope
import java.io.File
import tech.intrador.tailterm.Machine

/** Unsupported-file state owned by the Android layer; the editor and downloads live in core. */
data class FileUiState(
    val selectedFile: FileEntry? = null,
    /** A downloaded file that no installed app opens; shown instead of an empty chooser. */
    val noAppFor: FileEntry? = null,
)

/** One visit to the file browser: the exact Machine tapped and the ViewModel store for it. */
class FilesVisit(val machine: Machine, val viewModelStore: ViewModelStore)

/**
 * Keeps the exact Machine tapped across rotation. Every visit gets its own [ViewModelStore], so
 * leaving can clear the whole file browser without touching the Activity's other ViewModels and
 * a later visit cannot inherit the previous Machine's Login user or pins.
 */
class FilesNavigationViewModel : ViewModel() {
    var visit by mutableStateOf<FilesVisit?>(null)
        private set

    fun open(machine: Machine) {
        visit?.viewModelStore?.clear()
        visit = FilesVisit(machine, ViewModelStore())
    }

    fun close() {
        visit?.viewModelStore?.clear()
        visit = null
    }

    override fun onCleared() {
        visit?.viewModelStore?.clear()
    }
}

/** Adapts the visit's File browser to Compose. Editing and downloading live in the browser itself. */
class FilesViewModel(
    services: FileBrowserServices,
    machine: Machine,
) : ViewModel() {
    var fileState by mutableStateOf(FileUiState())
        private set

    private val browser = FileBrowser(
        connector = services.connector,
        machine = machine,
        scope = viewModelScope,
        onOpenFile = ::openFile,
        downloadCache = services.downloadCache,
        downloadCacheReady = services.downloadCacheReady,
        drafts = services.drafts,
        records = services.records,
    )
    val browsing = browser.state

    /** How far each preview image still on its way has come, by [previewImagePath]. */
    val previewImageProgress = browser.previewImageProgress

    fun start() {
        browser.dispatch(FileBrowserEvent.Start)
    }

    fun refresh() {
        browser.dispatch(FileBrowserEvent.Refresh)
    }

    fun retryListing() {
        browser.dispatch(FileBrowserEvent.RetryListing)
    }

    fun rememberScroll(path: String, position: FolderScrollPosition) {
        browser.dispatch(FileBrowserEvent.RememberScroll(path, position))
    }

    fun toggleHidden() {
        browser.dispatch(FileBrowserEvent.ToggleHidden)
    }

    fun open(entry: FileEntry) {
        browser.dispatch(FileBrowserEvent.Open(entry))
    }

    fun jumpTo(path: String) {
        browser.dispatch(FileBrowserEvent.JumpTo(path))
    }

    fun openPathEntry() {
        browser.dispatch(FileBrowserEvent.OpenPathEntry)
    }

    fun dismissPathEntry() {
        browser.dispatch(FileBrowserEvent.DismissPathEntry)
    }

    private fun openFile(entry: FileEntry, action: OpenAction) {
        when (action) {
            // Text editing and downloads run in the core File browser; the cache is always wired.
            OpenAction.EditText, OpenAction.ViewImage, is OpenAction.OpenExternally -> Unit
            OpenAction.Unsupported -> fileState = fileState.copy(selectedFile = entry)
        }
    }

    fun editorEvent(event: EditorEvent): Boolean = browser.dispatch(FileBrowserEvent.Editor(event))

    fun syncEditorText(textRevision: Int, text: String) {
        if (browsing.value.editor?.textRevision == textRevision) editorEvent(EditorEvent.Edit(text))
    }

    fun dismissEditorOpenRefusal() {
        browser.dispatch(FileBrowserEvent.DismissEditorOpenRefusal)
    }

    /** The path on the Machine of the preview image [reference]; null when it is not one to fetch. */
    fun previewImagePath(reference: String): String? = browser.previewImagePath(reference)

    /** The cached copy of the preview image [reference], or null when it cannot be shown. */
    suspend fun previewImage(reference: String): File? = browser.previewImage(reference)

    fun dismissFile() {
        fileState = fileState.copy(selectedFile = null)
    }

    /**
     * Ends the download: cancels a transfer still running, or closes the image viewer,
     * the failure or the hand-off. The browser owns the cached copy's lifetime.
     */
    fun dismissDownload() {
        browser.dispatch(FileBrowserEvent.CancelDownload)
    }

    /** Downloads the failed file again: the same file, after a reconnect when the connection is gone. */
    fun retryDownload() {
        browser.dispatch(FileBrowserEvent.RetryDownload)
    }

    /**
     * The screen is about to hand the ready file to another app. Ending the download here keeps a
     * rotation from offering the same chooser twice; the cached copy stays for that app.
     */
    fun externalOpenStarted() {
        browser.dispatch(FileBrowserEvent.CancelDownload)
    }

    /** The hand-off found no app that opens the file; show that instead of an empty chooser. */
    fun externalNoApp(entry: FileEntry) {
        fileState = fileState.copy(noAppFor = entry)
    }

    fun dismissNoApp() {
        fileState = fileState.copy(noAppFor = null)
    }

    fun goTo(path: String) {
        browser.dispatch(FileBrowserEvent.GoTo(path))
    }

    /** Back retraces the owner's steps; false once back where the visit started, so the caller leaves. */
    fun goBack(): Boolean = browser.dispatch(FileBrowserEvent.Back)

    fun reconnect() {
        fileState = fileState.copy(noAppFor = null)
        browser.dispatch(FileBrowserEvent.Reconnect)
    }

    fun close() {
        fileState = fileState.copy(noAppFor = null)
        browser.dispatch(FileBrowserEvent.Close)
    }

    override fun onCleared() {
        close()
    }

    fun acceptHostKey() {
        browser.dispatch(FileBrowserEvent.AcceptHostKey)
    }

    fun declineHostKey() {
        browser.dispatch(FileBrowserEvent.DeclineHostKey)
    }

    fun cancelApproval() {
        browser.dispatch(FileBrowserEvent.CancelApproval)
    }

    fun approvalOpened() {
        browser.dispatch(FileBrowserEvent.ApprovalOpened)
    }
}
