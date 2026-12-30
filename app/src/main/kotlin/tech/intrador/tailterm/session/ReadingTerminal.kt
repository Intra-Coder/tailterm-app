package tech.intrador.tailterm.session

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.MutableFloatState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import org.connectbot.terminal.ModifierManager
import org.connectbot.terminal.ScrollController
import org.connectbot.terminal.SelectionController
import org.connectbot.terminal.Terminal
import org.connectbot.terminal.TerminalEmulator
import tech.intrador.tailterm.TerminalFontSize

@Composable
internal fun ReadingTerminal(
    terminalEmulator: TerminalEmulator,
    keyboardEnabled: Boolean,
    fontSizeState: MutableFloatState,
    session: () -> Session?,
    windowSize: () -> WindowSize?,
    modifier: Modifier = Modifier,
    modifierManager: ModifierManager? = null,
    onPasteRequest: (() -> Unit)? = null,
    onSelectionController: (SelectionController) -> Unit = {},
    onScrollController: (ScrollController) -> Unit = {},
) {
    var fontSize by fontSizeState
    var selection by remember(terminalEmulator) { mutableStateOf<SelectionController?>(null) }
    // The family's two weights are parsed once and remembered for the emulator's lifetime.
    val assets = LocalContext.current.assets
    val typeface = remember { TerminalFont.load(assets) }
    Box(modifier.pointerInput(terminalEmulator, fontSizeState) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            var pinching = false
            var drag: ScrollDrag? = null
            // A selection owns one-finger drags: its handles and its own scrolling.
            var mayScroll = true
            do {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                if (event.changes.count { it.pressed } >= 2) {
                    pinching = true
                    // Changing the base font size makes termlib recalculate the PTY grid.
                    fontSize = TerminalFontSize.limited(fontSize * event.calculateZoom())
                }
                val finger = event.changes.firstOrNull { it.id == down.id }
                // A double tap starts selecting after the finger is down, so ask on every move.
                if (drag == null && selection?.isSelectionActive == true) mayScroll = false
                if (!pinching && mayScroll && finger != null && finger.pressed) {
                    var dy = finger.positionChange().y
                    if (drag == null) {
                        val travel = finger.position - down.position
                        // Held still this long, the finger is selecting text in termlib.
                        if (finger.uptimeMillis - down.uptimeMillis >= viewConfiguration.longPressTimeoutMillis) {
                            mayScroll = false
                        } else if (travel.getDistance() > viewConfiguration.touchSlop) {
                            val current = session()
                            val cells = windowSize()
                            mayScroll = abs(travel.y) > abs(travel.x) && current?.takesScroll == true && cells != null
                            if (mayScroll) {
                                drag = ScrollDrag(current!!, cells!!, size.width, size.height)
                                dy = travel.y
                            }
                        }
                    }
                    drag?.move(finger.position.x, finger.position.y, dy)
                }
                // Claim the pinch before termlib can start its temporary visual zoom, and the drag
                // before it scrolls its own history. Taps and long presses stay with termlib.
                if (pinching || drag != null) event.changes.forEach { it.consume() }
            } while (event.changes.any { it.pressed })
        }
    }) {
        Terminal(
            terminalEmulator = terminalEmulator,
            modifier = Modifier.matchParentSize(),
            typeface = typeface,
            initialFontSize = fontSize.sp,
            backgroundColor = SessionScheme.terminalBackground,
            foregroundColor = SessionScheme.terminalForeground,
            keyboardEnabled = keyboardEnabled,
            modifierManager = modifierManager,
            onPasteRequest = onPasteRequest,
            onSelectionControllerAvailable = {
                selection = it
                onSelectionController(it)
            },
            onScrollControllerAvailable = onScrollController,
        )
    }
}
