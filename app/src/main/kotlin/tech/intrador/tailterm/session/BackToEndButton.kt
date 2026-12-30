package tech.intrador.tailterm.session

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import tech.intrador.tailterm.R

/**
 * Returns from the terminal's history to the end of the output, without opening the keyboard. It
 * shows only while there is an end to return to, just above the last row, and gives way to an open
 * selection, whose handles may be under it, and to a terminal too short to hold it there. A dot,
 * also read by TalkBack, says that output arrived below the text being read.
 */
@Composable
internal fun BoxScope.BackToEndButton(controls: TerminalControls) {
    val scroll = controls.scroll ?: return
    val height = with(LocalDensity.current) { TouchTarget.toPx() }
    val visible by remember(scroll, height) {
        derivedStateOf {
            scroll.scrollbackPosition > 0 && scroll.lastRowTop >= height && controls.selection?.isSelectionActive != true
        }
    }
    if (!visible) return
    val label = stringResource(R.string.session_back_to_end)
    val newOutput = if (scroll.hasNewOutput) stringResource(R.string.session_back_to_end_new_output) else null
    Box(
        Modifier.align(Alignment.TopEnd)
            // Read while placing, so output that arrives does not recompose the button.
            .offset { IntOffset(0, (scroll.lastRowTop - height).toInt()) }
            .size(TouchTarget)
            .clip(CircleShape)
            .clickable(role = Role.Button, onClick = scroll::scrollToBottom)
            .semantics {
                contentDescription = label
                if (newOutput != null) stateDescription = newOutput
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(40.dp)
                .background(SessionScheme.surfaceContainerHigh, CircleShape)
                .border(1.dp, SessionScheme.outline, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(R.drawable.session_symbol_arrow_downward), contentDescription = null, tint = SessionScheme.keyForeground)
            if (newOutput != null) {
                Box(Modifier.align(Alignment.TopEnd).size(12.dp).background(SessionScheme.accent, CircleShape))
            }
        }
    }
}

private val TouchTarget = 48.dp
