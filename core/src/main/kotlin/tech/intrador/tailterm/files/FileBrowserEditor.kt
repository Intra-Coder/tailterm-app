package tech.intrador.tailterm.files

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

sealed interface EditorEvent {
    data object TogglePreview : EditorEvent
    data object Close : EditorEvent
    data class Edit(val text: String) : EditorEvent
    data object Save : EditorEvent
    /** From the leave prompt: saves, and closes only once that save succeeded. */
    data object SaveAndClose : EditorEvent

    /** From the conflict warning: saves the draft over the changed file. */
    data object Overwrite : EditorEvent

    /** From the conflict warning: replaces the draft with the Machine's text. */
    data object Reload : EditorEvent

    /** From the conflict warning: back to the draft; the conflict stays pending. */
    data object CancelConflict : EditorEvent
    data object Discard : EditorEvent
    data object KeepEditing : EditorEvent

    /** From the notice of a recovered draft: replaces it with the Machine's text and forgets it. */
    data object DiscardDraft : EditorEvent
    data object AcknowledgeMismatch : EditorEvent
    data object RetryRead : EditorEvent
}

/** The one status the editor shows for its draft. */
enum class EditorStatus { SAVING, SAVED, UNSAVED }

data class EditorOpenRefusal(val entry: FileEntry, val error: RemoteFilesError.TooLarge)

/** The open editor's draft and the state the owner can see or act on. */
data class EditorState(
    val entry: FileEntry,
    val text: String = "",
    val loading: Boolean = true,
    val previewing: Boolean = false,
    val readError: RemoteFilesError? = null,
    val saving: Boolean = false,
    val justSaved: Boolean = false,
    val dirty: Boolean = false,
    /** The conflict warning is shown. */
    val conflict: Boolean = false,
    val confirmingLeave: Boolean = false,
    val saveError: RemoteFilesError? = null,
    val reloadError: RemoteFilesError? = null,
    val reloading: Boolean = false,
    val hostKeyMismatch: RemoteFilesError.HostKeyMismatch? = null,
    val hostKeyMismatchSeen: Boolean = false,
    /** [text] began as a draft an earlier visit left unsaved; until it is saved or discarded. */
    val recoveredDraft: Boolean = false,
    /** Changes whenever [text] is replaced, never on a local edit. */
    val textRevision: Int = 0,
    /**
     * The Machine's file changed after it was read and the owner has not yet chosen to reload
     * or overwrite; the next save shows the warning again without writing.
     */
    val conflictPending: Boolean = false,
    /** A leave prompt's "Salvar e fechar" waits for the save in flight. */
    val closingAfterSave: Boolean = false,
) {
    val status: EditorStatus?
        get() = when {
            saving -> EditorStatus.SAVING
            dirty -> EditorStatus.UNSAVED
            justSaved -> EditorStatus.SAVED
            else -> null
        }
    val isMarkdown: Boolean get() = RemotePath.extensionOf(entry.name) == "md"
    val canSave: Boolean get() = dirty && !saving && !reloading && hostKeyMismatch == null

    /** Whether the leave prompt can offer "Salvar e fechar". */
    val canSaveAndClose: Boolean get() = (dirty || saving) && !reloading && hostKeyMismatch == null
    val canRetryRead: Boolean get() = hostKeyMismatch == null && when (readError) {
        RemoteFilesError.NotFound, is RemoteFilesError.Disconnected, is RemoteFilesError.Failure -> true
        else -> false
    }
}

internal class FileBrowserEditor(
    private val scope: CoroutineScope,
    private val current: () -> EditorState?,
    private val show: (EditorState?) -> Unit,
    private val connection: () -> RemoteFiles?,
    private val noConnectionError: () -> RemoteFilesError,
    private val reconnect: () -> Unit,
    private val onMismatch: (RemoteFiles, RemoteFilesError.HostKeyMismatch) -> Boolean,
    private val drafts: FileBrowserDrafts,
) {
    private var job: Job? = null

    /** What the draft is compared with and saved over; under a recovered draft, with the draft's own version. */
    private var saved: RemoteText? = null

    /** The file as last read, for discarding a recovered draft. */
    private var onMachine: RemoteText? = null
    private var waitingToRetryRead = false
    private var textRevision = 0

    fun open(files: RemoteFiles, entry: FileEntry) {
        close()
        val editor = EditorState(entry, textRevision = ++textRevision)
        show(editor.copy(previewing = editor.isMarkdown))
        read(files, editor, reload = false)
    }

    fun dispatch(event: EditorEvent): Boolean {
        val editor = current() ?: return event == EditorEvent.AcknowledgeMismatch
        when (event) {
            EditorEvent.TogglePreview -> if (editor.isMarkdown && saved != null) {
                show(editor.copy(previewing = !editor.previewing))
            }
            EditorEvent.Close -> if (editor.dirty || editor.saving) {
                show(editor.copy(confirmingLeave = true))
            } else {
                close()
            }
            is EditorEvent.Edit -> if (saved != null && !editor.reloading && !editor.previewing) edit(editor, event.text)
            EditorEvent.Save -> if (editor.canSave) save(editor, overwrite = false)
            EditorEvent.SaveAndClose -> if (editor.confirmingLeave) saveAndClose(editor)
            EditorEvent.Overwrite -> if (editor.conflict) save(editor, overwrite = true)
            EditorEvent.Reload -> if (editor.conflict) reload(editor)
            EditorEvent.CancelConflict -> show(editor.copy(conflict = false))
            EditorEvent.Discard -> if (editor.confirmingLeave) {
                drafts.discard(editor.entry.path)
                close()
            }
            EditorEvent.KeepEditing -> show(editor.copy(confirmingLeave = false, closingAfterSave = false))
            EditorEvent.AcknowledgeMismatch -> {
                if (editor.hostKeyMismatch == null) return false
                if (!editor.dirty && !editor.saving) return true
                show(editor.copy(hostKeyMismatchSeen = true, confirmingLeave = true))
                return false
            }
            EditorEvent.DiscardDraft -> if (editor.recoveredDraft && !editor.saving && !editor.reloading) discardDraft(editor)
            EditorEvent.RetryRead -> retryRead(editor)
        }
        return true
    }

    private fun edit(editor: EditorState, text: String) {
        if (text == editor.text) return
        val dirty = text != saved?.text
        // Typing never moves the version saved over, even through the Machine's own text: only
        // discarding, reloading or overwriting settles a file that changed.
        val recovered = editor.recoveredDraft && dirty
        show(
            editor.copy(
                text = text,
                dirty = dirty,
                recoveredDraft = recovered,
                justSaved = false,
                saveError = null,
                reloadError = null,
            ),
        )
        if (dirty) keepDraft(editor.entry.path, text) else drafts.discard(editor.entry.path)
    }

    private fun keepDraft(path: String, text: String) {
        saved?.let { drafts.keep(path, EditorDraft(text, it.version, it.format)) }
    }

    private fun discardDraft(editor: EditorState) {
        val text = onMachine ?: return
        drafts.discard(editor.entry.path)
        saved = text
        show(
            editor.copy(
                text = text.text,
                textRevision = ++textRevision,
                dirty = false,
                recoveredDraft = false,
                conflict = false,
                conflictPending = false,
                saveError = null,
                reloadError = null,
            ),
        )
    }

    private fun saveAndClose(editor: EditorState) {
        if (!editor.canSaveAndClose) return
        val closing = editor.copy(confirmingLeave = false, closingAfterSave = true)
        // A save already in flight is awaited; what was typed since is saved after it.
        if (editor.saving) show(closing) else save(closing, overwrite = false)
    }

    private fun save(editor: EditorState, overwrite: Boolean) {
        val original = saved ?: return
        if (editor.saving || editor.reloading || editor.hostKeyMismatch != null) return
        if (editor.conflictPending && !overwrite) {
            // The owner cancelled this conflict; nothing is written until they choose.
            show(editor.copy(conflict = true, closingAfterSave = false, justSaved = false))
            return
        }
        val saving = editor.copy(
            saving = true,
            justSaved = false,
            saveError = null,
            conflict = false,
            reloadError = null,
        )
        val files = connection()
        if (files == null) {
            show(saving.copy(saving = false, closingAfterSave = false, saveError = noConnectionError()))
            return
        }
        show(saving)
        runOperation(files, onFailure = { error ->
            update {
                // A failed "Salvar e fechar" stays open, as after a plain save.
                val failed = it.copy(saving = false, closingAfterSave = false)
                if (error == RemoteFilesError.Conflict) failed.copy(conflict = true, conflictPending = true)
                else failed.copy(saveError = error)
            }
        }) {
            val version = files.saveText(editor.entry.path, editor.text, original.version, original.format, overwrite)
            ensureActive()
            saved = original.copy(text = editor.text, version = version)
            val after = current() ?: return@runOperation
            val dirty = after.text != editor.text
            if (dirty) keepDraft(editor.entry.path, after.text) else drafts.discard(editor.entry.path)
            val done = after.copy(
                saving = false,
                justSaved = true,
                dirty = dirty,
                recoveredDraft = false,
                conflictPending = false,
            )
            when {
                !done.closingAfterSave -> show(done)
                dirty -> {
                    show(done)
                    save(done, overwrite = false)
                }
                else -> close()
            }
        }
    }

    private fun reload(editor: EditorState) {
        if (editor.saving || editor.reloading || editor.hostKeyMismatch != null) return
        val reloading = editor.copy(
            conflict = false,
            reloading = true,
            saveError = null,
            reloadError = null,
        )
        val files = connection()
        if (files == null) {
            show(reloading.copy(reloading = false, reloadError = noConnectionError()))
            return
        }
        show(reloading)
        read(files, reloading, reload = true)
    }

    private fun read(files: RemoteFiles, editor: EditorState, reload: Boolean) {
        runOperation(files, onFailure = { error ->
            update {
                if (reload) it.copy(reloading = false, reloadError = error)
                else it.copy(loading = false, readError = error)
            }
        }) {
            val path = editor.entry.path
            val text = files.readText(path)
            val kept = if (reload) null else drafts.load(path)
            ensureActive()
            // A draft the Machine already holds was saved just before the app ended.
            val draft = kept?.takeIf { it.text != text.text }
            if (reload || kept != null && draft == null) drafts.discard(path)
            onMachine = text
            // The draft goes on over the version it was typed over: if the file changed since,
            // saving it is the same conflict as when the file changes under an open editor.
            saved = if (draft == null) text else text.copy(version = draft.version, format = draft.format)
            update {
                it.copy(
                    text = draft?.text ?: text.text,
                    textRevision = ++textRevision,
                    loading = false,
                    reloading = false,
                    justSaved = false,
                    dirty = draft != null,
                    recoveredDraft = draft != null,
                    conflictPending = false,
                )
            }
        }
    }

    private fun retryRead(editor: EditorState) {
        if (!editor.canRetryRead) return
        val files = connection()
        show(editor.copy(loading = true, readError = null))
        if (files == null || editor.readError is RemoteFilesError.Disconnected) {
            waitingToRetryRead = true
            reconnect()
        } else {
            read(files, editor, reload = false)
        }
    }

    fun finishReconnect(files: RemoteFiles?) {
        if (!waitingToRetryRead) return
        waitingToRetryRead = false
        val editor = current() ?: return
        if (files != null) read(files, editor, reload = false)
        else show(editor.copy(loading = false, readError = noConnectionError()))
    }

    fun noteMismatch(error: RemoteFilesError.HostKeyMismatch) {
        job?.cancel()
        job = null
        waitingToRetryRead = false
        update {
            it.copy(
                hostKeyMismatch = error,
                loading = false,
                readError = error.takeIf { saved == null },
                saving = false,
                closingAfterSave = false,
                saveError = null,
                reloading = false,
                reloadError = null,
                conflict = false,
            )
        }
    }

    private fun runOperation(
        files: RemoteFiles,
        onFailure: (RemoteFilesError) -> Unit,
        operation: suspend CoroutineScope.() -> Unit,
    ) {
        job = scope.launch {
            try {
                operation()
            } catch (failure: RemoteFilesException) {
                ensureActive()
                val error = failure.error
                if (error is RemoteFilesError.HostKeyMismatch) {
                    // The connection may have been replaced before this reply arrived.
                    if (!onMismatch(files, error)) onFailure(RemoteFilesError.Disconnected())
                } else {
                    onFailure(error)
                }
            }
        }
    }

    private fun update(change: (EditorState) -> EditorState) {
        current()?.let { show(change(it)) }
    }

    /** Closes the editor. Text still unsaved, when the visit ends without a choice, stays as a draft. */
    fun close() {
        drafts.flush()
        job?.cancel()
        job = null
        saved = null
        onMachine = null
        waitingToRetryRead = false
        show(null)
    }
}

/** Removes CRs from CRLF pairs wholly inside one inserted range, right to left. */
fun normalizeEditorInput(text: CharSequence, start: Int, end: Int, deleteAt: (Int) -> Unit) {
    var index = end - 2
    while (index >= start) {
        if (text[index] == '\r' && text[index + 1] == '\n') {
            deleteAt(index)
            // The preceding character was followed by CR in the original input.
            index--
        }
        index--
    }
}
