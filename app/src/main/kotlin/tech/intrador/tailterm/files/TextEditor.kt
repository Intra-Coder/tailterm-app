package tech.intrador.tailterm.files

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.InputTransformation
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import tech.intrador.tailterm.R
import tech.intrador.tailterm.session.ApprovalPanel
import tech.intrador.tailterm.ScreenBackHandler
import tech.intrador.tailterm.theme.bodyMonospace
import tech.intrador.tailterm.theme.spacing

/**
 * Edits one `.md` or `.txt` file of the Machine in a monospace text field with the phone
 * keyboard, with Salvar at the bottom above it. Leaving with unsaved changes offers "Salvar e
 * fechar", "Descartar" and "Continuar editando"; a failed save keeps the owner's text.
 */
@Composable
internal fun TextEditor(
    editor: EditorState,
    field: TextFieldState,
    approval: FilesApproval?,
    viewModel: FilesViewModel,
    onEditorEvent: (EditorEvent) -> Unit,
    modifier: Modifier = Modifier,
) {
    ScreenBackHandler(enabled = true) { onEditorEvent(EditorEvent.Close) }

    Scaffold(modifier = modifier) { contentPadding ->
        // No imePadding here: the window's adjustResize already ends the window at the
        // keyboard's top (as the browser listing shows), and WindowInsets.ime still reports
        // the keyboard's height, so padding once more subtracted it a second time and
        // crushed the header and the text.
        Column(
            Modifier
                .fillMaxSize()
                .padding(contentPadding),
        ) {
            EditorHeader(editor, onEditorEvent)
            HorizontalDivider()
            if (editor.recoveredDraft) RecoveredDraftNotice(editor, onEditorEvent)
            val path = editor.entry.path
            val mismatch = editor.hostKeyMismatch
            if (mismatch != null && editor.readError == null) {
                FailureNotice(mismatch, ErrorContext.EDITOR_SAVE, path, viewModel)
            }
            editor.saveError?.let {
                FailureNotice(it, ErrorContext.EDITOR_SAVE, path, viewModel)
            }
            editor.reloadError?.let {
                FailureNotice(it, ErrorContext.EDITOR_READ, path, viewModel)
            }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when {
                    // A reconnect waiting for an Approval; cancelling it keeps the text here and
                    // leaves the browser behind usable.
                    approval != null -> Column(Modifier.fillMaxSize()) {
                        ApprovalPanel(
                            url = approval.url,
                            browserOpened = approval.browserOpened,
                            message = stringResource(R.string.files_approval_message),
                            onOpened = viewModel::approvalOpened,
                            onCancel = viewModel::cancelApproval,
                        )
                    }

                    editor.readError != null -> ReadFailure(editor, onEditorEvent)

                    editor.loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator()
                    }

                    editor.previewing && editor.isMarkdown -> MarkdownPreview(
                        text = editor.text,
                        markdownPath = editor.entry.path,
                        viewModel = viewModel,
                        modifier = Modifier.fillMaxSize(),
                    )

                    else -> TextField(
                        state = field,
                        inputTransformation = normalizePastedLineBreaks,
                        readOnly = editor.reloading,
                        textStyle = MaterialTheme.typography.bodyMonospace,
                        keyboardOptions = KeyboardOptions(
                            capitalization = KeyboardCapitalization.None,
                            autoCorrectEnabled = false,
                            keyboardType = KeyboardType.Text,
                        ),
                        colors = TextFieldDefaults.colors(
                            focusedIndicatorColor = Color.Transparent,
                            unfocusedIndicatorColor = Color.Transparent,
                        ),
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
            if (approval == null && !editor.loading && editor.readError == null && (!editor.previewing || editor.dirty)) {
                HorizontalDivider()
                SaveBar(editor, onEditorEvent)
            }
        }
    }

    if (editor.confirmingLeave) {
        AlertDialog(
            onDismissRequest = { onEditorEvent(EditorEvent.KeepEditing) },
            title = { Text(stringResource(R.string.files_editor_leave_title)) },
            text = { Text(stringResource(R.string.files_editor_leave_text, editor.entry.name)) },
            confirmButton = {
                DialogActions {
                    if (editor.canSaveAndClose) {
                        TextButton(onClick = { onEditorEvent(EditorEvent.SaveAndClose) }) {
                            Text(stringResource(R.string.files_editor_save_and_close))
                        }
                    }
                    TextButton(
                        onClick = { onEditorEvent(EditorEvent.Discard) },
                        colors = destructiveButtonColors(),
                    ) {
                        Text(stringResource(R.string.files_editor_discard))
                    }
                    TextButton(onClick = { onEditorEvent(EditorEvent.KeepEditing) }) {
                        Text(stringResource(R.string.files_editor_keep))
                    }
                }
            },
        )
    }

    if (editor.conflict) {
        // Both ways forward lose something, so both look destructive and neither asks twice;
        // Cancelar keeps the draft and the conflict, and writes nothing.
        AlertDialog(
            onDismissRequest = { onEditorEvent(EditorEvent.CancelConflict) },
            title = { Text(stringResource(R.string.files_editor_conflict_title)) },
            text = { Text(remoteFilesErrorText(RemoteFilesError.Conflict, ErrorContext.EDITOR_SAVE, editor.entry.path)) },
            confirmButton = {
                DialogActions {
                    TextButton(
                        onClick = { onEditorEvent(EditorEvent.Reload) },
                        colors = destructiveButtonColors(),
                    ) {
                        Text(stringResource(R.string.files_editor_reload))
                    }
                    TextButton(
                        onClick = { onEditorEvent(EditorEvent.Overwrite) },
                        colors = destructiveButtonColors(),
                    ) {
                        Text(stringResource(R.string.files_editor_overwrite))
                    }
                    TextButton(onClick = { onEditorEvent(EditorEvent.CancelConflict) }) {
                        Text(stringResource(R.string.files_editor_conflict_cancel))
                    }
                }
            },
        )
    }
}

/** Three dialog actions stacked at the end, the way out last, so long labels never wrap. */
@Composable
private fun DialogActions(content: @Composable ColumnScope.() -> Unit) {
    Column(horizontalAlignment = Alignment.End, content = content)
}

@Composable
private fun destructiveButtonColors() =
    ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)

private val normalizePastedLineBreaks = InputTransformation {
    // Apply from the right so earlier ranges keep their offsets. No buffer mutation for ordinary IME edits.
    var selectionStart = selection.start
    var selectionEnd = selection.end
    val text = asCharSequence()
    for (change in changes.changeCount - 1 downTo 0) {
        val range = changes.getRange(change)
        normalizeEditorInput(text, range.min, range.max) { index ->
            delete(index, index + 1)
            if (selectionStart > index) selectionStart--
            if (selectionEnd > index) selectionEnd--
        }
    }
    val adjustedSelection = TextRange(selectionStart, selectionEnd)
    if (selection != adjustedSelection) selection = adjustedSelection
}

@Composable
private fun EditorHeader(editor: EditorState, onEditorEvent: (EditorEvent) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = MaterialTheme.spacing.sm, vertical = MaterialTheme.spacing.xs),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(onClick = { onEditorEvent(EditorEvent.Close) }) {
            Icon(
                painterResource(R.drawable.session_symbol_arrow_back),
                contentDescription = stringResource(R.string.files_nav_back),
            )
        }
        Column(Modifier.weight(1f)) {
            val name = editor.entry.name
            Text(
                if (editor.dirty) stringResource(R.string.files_editor_title_unsaved, name) else name,
                style = MaterialTheme.typography.titleMedium,
                maxLines = 1,
                overflow = TextOverflow.MiddleEllipsis,
                // The mark is visual; the status line below says it in words.
                modifier = Modifier.clearAndSetSemantics {
                    contentDescription = name
                    heading()
                },
            )
            val status = if (editor.reloading) {
                stringResource(R.string.files_editor_reloading)
            } else {
                when (editor.status) {
                    EditorStatus.SAVING -> stringResource(R.string.files_editor_saving)
                    EditorStatus.UNSAVED -> stringResource(R.string.files_editor_unsaved)
                    EditorStatus.SAVED -> stringResource(R.string.files_editor_saved)
                    null -> null
                }
            }
            status?.let {
                Text(
                    it,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
        }
        if (editor.loading || editor.readError != null) return@Row
        if (editor.isMarkdown) {
            TextButton(onClick = { onEditorEvent(EditorEvent.TogglePreview) }) {
                Text(
                    stringResource(
                        if (editor.previewing) R.string.files_editor_edit else R.string.files_editor_preview,
                    ),
                )
            }
        }
    }
}

/**
 * Salvar at the bottom of the editor. The window already ends at the keyboard's top, so
 * as the last row of the editor's column it sits just above the keyboard, near the thumb, with
 * no inset of its own. It stays in place while the text is clean, so the text field never
 * shifts on the first keystroke, and turns into the filled, prominent control once there is
 * something to save.
 */
@Composable
private fun SaveBar(editor: EditorState, onEditorEvent: (EditorEvent) -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Button(
            onClick = { onEditorEvent(EditorEvent.Save) },
            enabled = editor.canSave,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm)
                .heightIn(min = MinimumTouchTarget),
        ) {
            if (editor.saving) {
                CircularProgressIndicator(
                    modifier = Modifier.size(ButtonDefaults.IconSize),
                    color = LocalContentColor.current,
                    strokeWidth = ProgressStroke,
                )
            } else {
                Icon(
                    painterResource(R.drawable.ic_check),
                    contentDescription = null,
                    modifier = Modifier.size(ButtonDefaults.IconSize),
                )
            }
            Spacer(Modifier.width(MaterialTheme.spacing.sm))
            Text(
                stringResource(if (editor.saving) R.string.files_editor_saving else R.string.files_editor_save),
            )
        }
    }
}

private val MinimumTouchTarget = 48.dp
private val ProgressStroke = 2.dp

/** Says the text is an earlier visit's unsaved draft, and lets the owner go back to the Machine's. */
@Composable
private fun RecoveredDraftNotice(editor: EditorState, onEditorEvent: (EditorEvent) -> Unit) {
    var confirming by rememberSaveable { mutableStateOf(false) }
    Surface(color = MaterialTheme.colorScheme.secondaryContainer, modifier = Modifier.fillMaxWidth()) {
        Row(
            Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                stringResource(R.string.files_editor_draft_recovered),
                color = MaterialTheme.colorScheme.onSecondaryContainer,
                modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
            )
            TextButton(
                onClick = { confirming = true },
                enabled = !editor.saving && !editor.reloading,
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSecondaryContainer),
            ) {
                Text(stringResource(R.string.files_editor_discard))
            }
        }
    }
    if (confirming) {
        // The draft exists nowhere else, so one tap beside the text does not erase it.
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text(stringResource(R.string.files_editor_draft_discard_title)) },
            text = { Text(stringResource(R.string.files_editor_draft_discard_text)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirming = false
                        onEditorEvent(EditorEvent.DiscardDraft)
                    },
                    colors = destructiveButtonColors(),
                ) {
                    Text(stringResource(R.string.files_editor_discard))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirming = false }) { Text(stringResource(R.string.files_editor_conflict_cancel)) }
            },
        )
    }
}

@Composable
private fun FailureNotice(error: RemoteFilesError, context: ErrorContext, path: String, viewModel: FilesViewModel) {
    Surface(color = MaterialTheme.colorScheme.errorContainer, modifier = Modifier.fillMaxWidth()) {
        Row(
            Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                remoteFilesErrorText(error, context, path),
                color = MaterialTheme.colorScheme.onErrorContainer,
                modifier = Modifier.weight(1f),
            )
            if (error is RemoteFilesError.Disconnected) {
                TextButton(onClick = viewModel::reconnect) { Text(stringResource(R.string.files_reconnect)) }
            }
        }
    }
}

@Composable
private fun ReadFailure(editor: EditorState, onEditorEvent: (EditorEvent) -> Unit) {
    val error = editor.readError ?: return
    Column(
        Modifier
            .fillMaxSize()
            .padding(MaterialTheme.spacing.xl),
        verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.lg, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            remoteFilesErrorText(error, ErrorContext.EDITOR_READ, editor.entry.path),
            color = MaterialTheme.colorScheme.onSurface,
        )
        if (editor.canRetryRead) {
            Button(onClick = { onEditorEvent(EditorEvent.RetryRead) }) {
                Text(stringResource(R.string.files_retry))
            }
        }
    }
}

