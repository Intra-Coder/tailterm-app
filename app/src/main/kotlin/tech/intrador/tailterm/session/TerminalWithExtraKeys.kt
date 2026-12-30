package tech.intrador.tailterm.session

import android.content.ClipboardManager
import android.content.Context
import android.widget.Toast
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import org.connectbot.terminal.ModifierManager
import org.connectbot.terminal.ScrollController
import org.connectbot.terminal.SelectionController
import tech.intrador.tailterm.ExtraKeysLayout
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.spacing

/** What the Session's menu does to the terminal on screen; one per tab. */
@Stable
internal class TerminalControls {
    /** Termlib's only public way to the text on screen; null until the terminal is composed. */
    var selection: SelectionController? = null

    /** The way out of the terminal's history; null until the terminal is composed. */
    var scroll by mutableStateOf<ScrollController?>(null)

    /** Shows the end of the output, as typing does. */
    fun backToEnd() {
        scroll?.scrollToBottom()
    }

    /** A paste of several lines waiting for the owner's confirmation. */
    var pendingPaste by mutableStateOf<PasteConfirmation?>(null)

    /** Pastes the clipboard into a connected Session, asking first when it has several lines. */
    fun requestPaste(context: Context, active: ActiveSession) {
        if (active.phase !is SessionPhase.Connected || pendingPaste != null) return
        active.stickyModifiers.clearTransients()
        val text = clipboardText(context) ?: return
        pendingPaste = active.requestPaste(text)
        if (pendingPaste == null) backToEnd()
    }

    /**
     * Copies the rows on screen and says so. Termlib copies only through its selection, which it
     * can't save and restore, so an open selection of the owner's is left alone and nothing is
     * copied. A blank screen leaves the clipboard as it was.
     */
    fun copyScreen(context: Context) {
        val selection = selection ?: return
        val message = if (selection.isSelectionActive) {
            R.string.session_copy_screen_selecting
        } else {
            selection.selectAllVisible()
            val copied = selection.copySelection().isNotEmpty()
            // Termlib keeps the selection open when it had nothing to copy.
            selection.clearSelection()
            if (copied) R.string.session_copy_screen_done else R.string.session_copy_screen_empty
        }
        Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
    }
}

@Composable
internal fun TerminalWithExtraKeys(
    active: ActiveSession,
    controls: TerminalControls,
    extraKeys: ExtraKeysLayout,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val keyboardEnabled = active.phase is SessionPhase.Connected
    // A confirmation belongs to the connection it was asked on.
    DisposableEffect(controls, keyboardEnabled) { onDispose { controls.pendingPaste = null } }
    val requestPaste = { controls.requestPaste(context, active) }
    Column(modifier) {
        // The margin stays outside ReadingTerminal: the columns sent to the Machine and every
        // touch position are measured inside it. The Session's own background shows through.
        Box(Modifier.weight(1f).fillMaxWidth().padding(horizontal = MaterialTheme.spacing.sm)) {
            ReadingTerminal(
                terminalEmulator = active.emulator,
                fontSizeState = active.fontSize,
                session = active.session,
                windowSize = active.windowSize,
                modifier = Modifier.fillMaxSize(),
                keyboardEnabled = keyboardEnabled,
                modifierManager = active.stickyModifiers,
                onPasteRequest = requestPaste,
                onSelectionController = { controls.selection = it },
                onScrollController = { controls.scroll = it },
            )
            BackToEndButton(controls)
        }
        if (keyboardEnabled) {
            ExtraKeysRow(active.emulator, active.stickyModifiers, requestPaste, extraKeys, onKeySent = controls::backToEnd)
        }
    }
    controls.pendingPaste?.let { paste ->
        AlertDialog(
            onDismissRequest = { controls.pendingPaste = null },
            title = { Text(stringResource(R.string.paste_confirm_title)) },
            text = { Text(stringResource(R.string.paste_confirm_message, paste.lineCount)) },
            confirmButton = {
                TextButton(onClick = {
                    controls.pendingPaste = null
                    paste.confirm()
                    controls.backToEnd()
                }) { Text(stringResource(R.string.extra_key_paste)) }
            },
            dismissButton = {
                TextButton(onClick = { controls.pendingPaste = null }) {
                    Text(stringResource(R.string.paste_cancel))
                }
            },
        )
    }
}

private fun clipboardText(context: Context): String? {
    val clipboard = context.getSystemService(ClipboardManager::class.java)
    val clip = clipboard?.primaryClip ?: return null
    if (clip.itemCount == 0) return null
    return clip.getItemAt(0).text?.toString()
}

/**
 * Sticky Ctrl and Alt for the extra-keys row and the keyboard. Only the UI state lives here:
 * the bytes that a Ctrl key produces are fixed by [legacyCtrlKeys], without per-key state.
 */
class StickyModifiers internal constructor() : ModifierManager {
    var ctrl by mutableStateOf(false)
    var alt by mutableStateOf(false)

    override fun isCtrlActive() = ctrl
    override fun isAltActive() = alt
    override fun isShiftActive() = false

    override fun clearTransients() {
        ctrl = false
        alt = false
    }

    fun takeMask(): Int {
        // libvterm's VTermModifier bit flags; the keyboard handler uses the same flags.
        val mask = (if (ctrl) 4 else 0) or (if (alt) 2 else 0)
        clearTransients()
        return mask
    }
}
