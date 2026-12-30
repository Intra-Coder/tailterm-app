package tech.intrador.tailterm.session

import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.indication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import org.connectbot.terminal.TerminalEmulator
import org.connectbot.terminal.VTermKey
import tech.intrador.tailterm.ExtraKey
import tech.intrador.tailterm.ExtraKeysLayout
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.spacing

/**
 * The extra keys in one visual style: every key is the same filled keycap on the bar's surface,
 * drawn 40 dp high inside a touch target of at least 48×48 dp, with its label at 13.01:1 on the
 * keycap when normal and at 8.94:1 when latched (Ctrl and Alt invert to the accent fill, and add
 * a bar under a bold label). The WCAG ratios are measured from [SessionScheme.keyForeground] on
 * [SessionScheme.surfaceContainerHigh] and [SessionScheme.onAccent] on
 * [SessionScheme.accent].
 *
 * Keys lie in tight groups of related keys (the four arrows together): 8 dp apart within a
 * group and 16 dp between groups. A fade covers an edge while more keys lie beyond it; the fade
 * disappears when the row is scrolled to that end. The keys, their order and their groups come
 * from the owner's [ExtraKeysLayout] ("Teclas extras"), through [extraKeyGroups].
 *
 * [onKeySent] follows every key that sends bytes; Ctrl and Alt alone send nothing.
 */
@Composable
internal fun ExtraKeysRow(
    emulator: TerminalEmulator,
    modifiers: StickyModifiers,
    requestPaste: () -> Unit,
    layout: ExtraKeysLayout,
    onKeySent: () -> Unit,
) {
    val groups = remember(layout) { extraKeyGroups(layout) }
    val scroll = rememberScrollState()
    Box(Modifier.fillMaxWidth().background(SessionScheme.barBackground)) {
        Row(
            Modifier.fillMaxWidth()
                .horizontalScroll(scroll)
                .padding(horizontal = MaterialTheme.spacing.sm),
            horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.lg),
        ) {
            for (group in groups) {
                Row(horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm)) {
                    for (id in group) {
                        ExtraKey(id, emulator, modifiers, requestPaste, onKeySent)
                    }
                }
            }
        }
        // The fades live in a matchParentSize overlay: the Box measures it after its other
        // children, at their size, so a fade never sets the row's height. Inside a bounded
        // Column that height would otherwise grow to the whole bound and leave the terminal
        // nothing. The overlay only draws; it handles no input, so keys under a fade stay usable.
        Box(Modifier.matchParentSize()) {
            if (scroll.canScrollBackward) {
                EdgeFade(Modifier.align(Alignment.CenterStart), atStart = true)
            }
            if (scroll.canScrollForward) {
                EdgeFade(Modifier.align(Alignment.CenterEnd), atStart = false)
            }
        }
    }
}

/**
 * One key of the row. The owner chooses and orders [ExtraKey]s, where the four arrows are one
 * choice; each id here is one keycap.
 */
internal enum class ExtraKeyId {
    Escape, Ctrl, Alt, Tab, Left, Up, Down, Right, Pipe, Slash, Dash, Tilde, Home, End, PageUp, PageDown, Paste,
}

/** The keycaps of the owner's row, in [ExtraKeysLayout.rowGroups]: the arrows expand to four. */
internal fun extraKeyGroups(layout: ExtraKeysLayout): List<List<ExtraKeyId>> =
    layout.rowGroups.map { group -> group.flatMap { it.keyIds } }

private val ExtraKey.keyIds: List<ExtraKeyId>
    get() = when (this) {
        ExtraKey.Escape -> listOf(ExtraKeyId.Escape)
        ExtraKey.Ctrl -> listOf(ExtraKeyId.Ctrl)
        ExtraKey.Alt -> listOf(ExtraKeyId.Alt)
        ExtraKey.Tab -> listOf(ExtraKeyId.Tab)
        ExtraKey.Arrows -> listOf(ExtraKeyId.Left, ExtraKeyId.Up, ExtraKeyId.Down, ExtraKeyId.Right)
        ExtraKey.Pipe -> listOf(ExtraKeyId.Pipe)
        ExtraKey.Tilde -> listOf(ExtraKeyId.Tilde)
        ExtraKey.Slash -> listOf(ExtraKeyId.Slash)
        ExtraKey.Dash -> listOf(ExtraKeyId.Dash)
        ExtraKey.Home -> listOf(ExtraKeyId.Home)
        ExtraKey.End -> listOf(ExtraKeyId.End)
        ExtraKey.PageUp -> listOf(ExtraKeyId.PageUp)
        ExtraKey.PageDown -> listOf(ExtraKeyId.PageDown)
        ExtraKey.Paste -> listOf(ExtraKeyId.Paste)
    }

@Composable
private fun ExtraKey(
    id: ExtraKeyId,
    emulator: TerminalEmulator,
    modifiers: StickyModifiers,
    requestPaste: () -> Unit,
    onKeySent: () -> Unit,
) {
    when (id) {
        ExtraKeyId.Ctrl -> KeyCap(id, latched = modifiers.ctrl) { modifiers.ctrl = !modifiers.ctrl }
        ExtraKeyId.Alt -> KeyCap(id, latched = modifiers.alt) { modifiers.alt = !modifiers.alt }
        ExtraKeyId.Paste -> KeyCap(id, latched = null, onClick = requestPaste)
        else -> KeyCap(id, latched = null) {
            dispatchKeyBytes(emulator, id, modifiers.takeMask())
            onKeySent()
        }
    }
}

/**
 * The bytes a byte-producing key sends, through [StickyModifiers.takeMask] so a latched Ctrl or
 * Alt applies to exactly this one key and the latch returns to normal after it.
 *
 * The emulator picks the bytes, because only it knows the program's cursor-key mode: Home and End,
 * like the arrows, send `CSI H` and `CSI F` normally and `SS3 H` and `SS3 F` in application mode;
 * Page Up and Page Down send `CSI 5~` and `CSI 6~` in both
 * ([keyboard.c](https://github.com/connectbot/termlib/blob/0.5.2/lib/src/main/cpp/libvterm/src/keyboard.c)).
 */
private fun dispatchKeyBytes(emulator: TerminalEmulator, id: ExtraKeyId, mask: Int) {
    when (id) {
        ExtraKeyId.Escape -> emulator.dispatchKey(mask, VTermKey.ESCAPE)
        ExtraKeyId.Tab -> emulator.dispatchKey(mask, VTermKey.TAB)
        ExtraKeyId.Left -> emulator.dispatchKey(mask, VTermKey.LEFT)
        ExtraKeyId.Up -> emulator.dispatchKey(mask, VTermKey.UP)
        ExtraKeyId.Down -> emulator.dispatchKey(mask, VTermKey.DOWN)
        ExtraKeyId.Right -> emulator.dispatchKey(mask, VTermKey.RIGHT)
        ExtraKeyId.Home -> emulator.dispatchKey(mask, VTermKey.HOME)
        ExtraKeyId.End -> emulator.dispatchKey(mask, VTermKey.END)
        ExtraKeyId.PageUp -> emulator.dispatchKey(mask, VTermKey.PAGEUP)
        ExtraKeyId.PageDown -> emulator.dispatchKey(mask, VTermKey.PAGEDOWN)
        ExtraKeyId.Pipe -> emulator.dispatchCharacter(mask, '|'.code)
        ExtraKeyId.Tilde -> emulator.dispatchCharacter(mask, '~'.code)
        ExtraKeyId.Slash -> emulator.dispatchCharacter(mask, '/'.code)
        ExtraKeyId.Dash -> emulator.dispatchCharacter(mask, '-'.code)
        ExtraKeyId.Ctrl, ExtraKeyId.Alt, ExtraKeyId.Paste ->
            error("$id sends no key bytes; it is not dispatched through dispatchKeyBytes")
    }
}

/**
 * The one keycap every extra key draws: the tonal fill of [SessionScheme.surfaceContainerHigh], or,
 * when a Ctrl or Alt is latched, the accent fill with a bold label and a bar under it, so the latch
 * never depends on colour alone. [latched] is null for keys that never latch. TalkBack reads a
 * latch key as a checkbox with its state in words; the other keys read their label, or the spoken
 * name of glyph and shortened keys such as the arrows, pipe and PgUp.
 */
@Composable
private fun KeyCap(id: ExtraKeyId, latched: Boolean?, onClick: () -> Unit) {
    val interactionSource = remember { MutableInteractionSource() }
    // The whole touch target takes the tap; only the keycap draws the ripple.
    val interaction = when (latched) {
        null -> Modifier.clickable(interactionSource, indication = null, role = Role.Button, onClick = onClick)
        else -> Modifier.toggleable(latched, interactionSource, indication = null, role = Role.Checkbox, onValueChange = { onClick() })
    }
    val fill = if (latched == true) SessionScheme.accent else SessionScheme.surfaceContainerHigh
    val labelColor = if (latched == true) SessionScheme.onAccent else SessionScheme.keyForeground
    val description = keyDescription(id)?.let { stringResource(it) }
    val state = latched?.let { stringResource(if (it) R.string.session_key_latched else R.string.session_key_not_latched) }
    Box(
        Modifier.widthIn(min = 48.dp)
            .heightIn(min = 48.dp)
            .semantics {
                if (description != null) contentDescription = description
                if (state != null) stateDescription = state
            }
            .then(interaction),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.widthIn(min = 48.dp)
                .heightIn(min = 40.dp)
                .clip(ExtraKeyShape)
                .background(fill)
                .border(1.dp, if (latched == true) SessionScheme.accent else SessionScheme.outline, ExtraKeyShape)
                .indication(interactionSource, LocalIndication.current),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                stringResource(keyTextRes(id)),
                // Narrow enough that the bold of a latched Ctrl or Alt fits the 48 dp cap: the row doesn't shift.
                modifier = Modifier.padding(horizontal = MaterialTheme.spacing.sm),
                color = labelColor,
                fontWeight = if (latched == true) FontWeight.Bold else null,
                style = MaterialTheme.typography.labelLarge,
                maxLines = 1,
                overflow = TextOverflow.Clip,
            )
            if (latched == true) {
                Box(
                    Modifier.align(Alignment.BottomCenter)
                        .padding(bottom = MaterialTheme.spacing.xs)
                        .size(width = 20.dp, height = 3.dp)
                        .background(labelColor, CircleShape),
                )
            }
        }
    }
}

/** The corners of a keycap, in the row and in its preview under "Teclas extras". */
internal val ExtraKeyShape = RoundedCornerShape(10.dp)

/** The solid fade that covers an edge while more keys lie beyond it, drawn over the keys. */
@Composable
private fun EdgeFade(modifier: Modifier, atStart: Boolean) {
    val colors = if (atStart) {
        listOf(SessionScheme.barBackground, Color.Transparent)
    } else {
        listOf(Color.Transparent, SessionScheme.barBackground)
    }
    Box(modifier.width(FadeWidth).fillMaxHeight().background(Brush.horizontalGradient(colors)))
}

private val FadeWidth = 24.dp

/** The keycap text; glyph keys are small enough that the cap stays near 48 dp wide. */
private fun keyTextRes(id: ExtraKeyId): Int = when (id) {
    ExtraKeyId.Escape -> R.string.extra_key_escape
    ExtraKeyId.Ctrl -> R.string.extra_key_ctrl
    ExtraKeyId.Alt -> R.string.extra_key_alt
    ExtraKeyId.Tab -> R.string.extra_key_tab
    ExtraKeyId.Left -> R.string.extra_key_left
    ExtraKeyId.Up -> R.string.extra_key_up
    ExtraKeyId.Down -> R.string.extra_key_down
    ExtraKeyId.Right -> R.string.extra_key_right
    ExtraKeyId.Pipe -> R.string.extra_key_pipe
    ExtraKeyId.Tilde -> R.string.extra_key_tilde
    ExtraKeyId.Slash -> R.string.extra_key_slash
    ExtraKeyId.Dash -> R.string.session_key_dash
    ExtraKeyId.Home -> R.string.session_key_home
    ExtraKeyId.End -> R.string.session_key_end
    ExtraKeyId.PageUp -> R.string.session_key_page_up
    ExtraKeyId.PageDown -> R.string.session_key_page_down
    ExtraKeyId.Paste -> R.string.extra_key_paste
}

/** The TalkBack name of a glyph or shortened key; word keys read their own text and need no description. */
private fun keyDescription(id: ExtraKeyId): Int? = when (id) {
    ExtraKeyId.Left -> R.string.extra_key_left_label
    ExtraKeyId.Up -> R.string.extra_key_up_label
    ExtraKeyId.Down -> R.string.extra_key_down_label
    ExtraKeyId.Right -> R.string.extra_key_right_label
    ExtraKeyId.Pipe -> R.string.extra_key_pipe_label
    ExtraKeyId.Tilde -> R.string.extra_key_tilde_label
    ExtraKeyId.Slash -> R.string.extra_key_slash_label
    ExtraKeyId.Dash -> R.string.session_key_dash_label
    ExtraKeyId.PageUp -> R.string.session_key_page_up_label
    ExtraKeyId.PageDown -> R.string.session_key_page_down_label
    else -> null
}
