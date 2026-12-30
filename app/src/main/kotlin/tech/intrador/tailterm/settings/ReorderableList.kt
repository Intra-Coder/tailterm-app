package tech.intrador.tailterm.settings

import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListItemInfo
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import tech.intrador.tailterm.R

/**
 * Drag-to-reorder for the keyed items of a `LazyColumn`, shared by the settings screens (the Seed
 * list, the extra keys). Only items whose key [rememberReorderableListState]'s
 * `isReorderable` accepts take part, and they must be contiguous; headers and footers in the same
 * list stay put and bound the drag.
 *
 * Modelled on the Compose foundation demo `LazyColumnDragAndDropDemo` (androidx-main):
 * - The dragged item is drawn where the finger holds it, in viewport coordinates (its start
 *   offset plus the drag so far), so neither a reorder nor a scroll moves it from under the
 *   finger. It is kept inside the visible part of the list, so it never slides under the top bar
 *   or out of the list's clip.
 * - When its centre crosses a neighbour, [onMove] gets the two keys. A move that involves the
 *   first visible item would otherwise make the list follow that item's key and jump, so the
 *   current first visible index and offset are re-requested with `requestScrollToItem`, which
 *   applies on the same remeasure as the data change.
 * - While the finger holds it past the top or bottom edge, the list scrolls every frame, faster
 *   the further past, and keeps reordering. It stops at the list's real ends, at a non-reorderable
 *   neighbour, on release, cancel or disposal.
 */
@Stable
class ReorderableListState internal constructor(
    val listState: LazyListState,
    private val onMove: State<(from: Any, to: Any) -> Unit>,
    private val reorderable: State<(key: Any) -> Boolean>,
) {
    /** The key of the item being dragged, or null. */
    var draggingKey: Any? by mutableStateOf(null)
        private set

    // Where the dragged item's start was in the viewport when the drag began, and the drag since.
    private var startOffset by mutableIntStateOf(0)
    private var dragged by mutableFloatStateOf(0f)

    // The dragged item's index right after the last move. Until the list has laid out again, its
    // layout still shows the item at the old place; targeting then would undo the move. A move the
    // caller declined never shows up, so the wait also ends after a few new layouts.
    private var pendingIndex: Int? = null
    private var pendingLayout: Any? = null
    private var layoutsSinceMove = 0

    private val layout get() = listState.layoutInfo

    private val draggingItem: LazyListItemInfo?
        get() = draggingKey?.let { key -> layout.visibleItemsInfo.firstOrNull { it.key == key } }

    /** The part of the viewport the owner sees: inside the content padding (under no bar). */
    private val visibleStart: Int get() = layout.viewportStartOffset + layout.beforeContentPadding
    private val visibleEnd: Int get() = layout.viewportEndOffset - layout.afterContentPadding

    /** Where the finger would put the dragged item's start, unclamped. */
    private val wantedStart: Float get() = startOffset + dragged

    /** Where the dragged item is drawn: [wantedStart] kept inside the visible part. */
    private fun drawnStart(item: LazyListItemInfo): Float {
        val max = (visibleEnd - item.size).toFloat()
        val min = visibleStart.toFloat()
        return if (max < min) min else wantedStart.coerceIn(min, max)
    }

    /** The translation of the dragged item from its laid-out place. */
    internal val translation: Float
        get() = draggingItem?.let { drawnStart(it) - it.offset } ?: 0f

    internal fun start(key: Any) {
        val item = layout.visibleItemsInfo.firstOrNull { it.key == key } ?: return
        draggingKey = key
        startOffset = item.offset
        dragged = 0f
        pendingIndex = null
        pendingLayout = null
    }

    internal fun drag(dy: Float) {
        if (draggingKey == null) return
        dragged += dy
        retarget()
    }

    internal fun end() {
        draggingKey = null
        dragged = 0f
        startOffset = 0
        pendingIndex = null
        pendingLayout = null
    }

    /** Moves the dragged item past the neighbour its drawn centre is over, if any. */
    private fun retarget() {
        val key = draggingKey ?: return
        val item = draggingItem ?: return
        pendingIndex?.let { expected ->
            val current = layout
            if (current !== pendingLayout) {
                pendingLayout = current
                layoutsSinceMove++
            }
            if (item.index != expected && layoutsSinceMove < 3) return
            pendingIndex = null
        }
        val centre = drawnStart(item) + item.size / 2f
        val target = layout.visibleItemsInfo.firstOrNull {
            it.key != key && reorderable.value(it.key) && centre >= it.offset && centre < it.offset + it.size
        } ?: return
        val first = listState.firstVisibleItemIndex
        if (item.index == first || target.index == first) {
            listState.requestScrollToItem(first, listState.firstVisibleItemScrollOffset)
        }
        pendingIndex = target.index
        pendingLayout = layout
        layoutsSinceMove = 0
        onMove.value(key, target.key)
    }

    /**
     * How far, in pixels, the list should scroll this frame for the finger's position: negative
     * towards the start, zero when the item is inside the visible part or nothing lies beyond.
     */
    internal fun autoScrollDelta(maxPerSecond: Float, frameSeconds: Float): Float {
        val item = draggingItem ?: return 0f
        val past = when {
            wantedStart < visibleStart -> wantedStart - visibleStart
            wantedStart + item.size > visibleEnd -> wantedStart + item.size - visibleEnd
            else -> return 0f
        }
        val forward = past > 0
        if (forward && !listState.canScrollForward || !forward && !listState.canScrollBackward) return 0f
        // A visible non-reorderable neighbour on that side (a header, a footer) bounds the list.
        val neighbour = layout.visibleItemsInfo.firstOrNull { it.index == item.index + if (forward) 1 else -1 }
        if (neighbour != null && !reorderable.value(neighbour.key)) return 0f
        val speed = (past / item.size).coerceIn(-1f, 1f) * maxPerSecond
        return speed * frameSeconds
    }

    /** Scrolls the list towards the finger, one frame at a time, until the drag ends. */
    internal suspend fun autoScroll(maxPerSecond: Float) {
        var last = withFrameNanos { it }
        while (draggingKey != null) {
            val now = withFrameNanos { it }
            val delta = autoScrollDelta(maxPerSecond, ((now - last) / 1e9f).coerceAtMost(0.05f))
            last = now
            if (delta != 0f) {
                try {
                    listState.scrollBy(delta)
                } catch (cancelled: CancellationException) {
                    // requestScrollToItem cancels a scroll in progress; only stop when the drag
                    // itself is gone.
                    currentCoroutineContext().ensureActive()
                }
                retarget()
            }
        }
    }
}

/**
 * @param onMove Moves the item keyed `from` to the place of the item keyed `to`.
 * @param isReorderable Whether a list key belongs to a reorderable item; the default treats every
 *   key as one.
 */
@Composable
fun rememberReorderableListState(
    listState: LazyListState,
    isReorderable: (key: Any) -> Boolean = { true },
    onMove: (from: Any, to: Any) -> Unit,
): ReorderableListState {
    val move = rememberUpdatedState(onMove)
    val reorderable = rememberUpdatedState(isReorderable)
    val state = remember(listState) { ReorderableListState(listState, move, reorderable) }
    // About one 56 dp row per 125 ms at full speed: quick on long lists, still easy to stop.
    val maxPerSecond = with(LocalDensity.current) { 450.dp.toPx() }
    val dragging = state.draggingKey != null
    LaunchedEffect(state, dragging) {
        if (dragging) state.autoScroll(maxPerSecond)
    }
    DisposableEffect(state) { onDispose { state.end() } }
    return state
}

/** Lifts the item keyed [key] above its neighbours and keeps it under the finger while dragged. */
fun Modifier.reorderableItem(state: ReorderableListState, key: Any): Modifier {
    val dragging = state.draggingKey == key
    return this
        .zIndex(if (dragging) 1f else 0f)
        .graphicsLayer { translationY = if (state.draggingKey == key) state.translation else 0f }
}

/**
 * The drag handle of the item keyed [key]: a 48 dp target that starts dragging on touch. It is
 * silent for TalkBack, which moves items through [moveActions] on the item instead.
 */
@Composable
fun ReorderHandle(state: ReorderableListState, key: Any, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val haptics = LocalHapticFeedback.current
    // An item that leaves the composition mid-drag takes its gesture with it; end the drag too.
    DisposableEffect(state, key) {
        onDispose { if (state.draggingKey == key) state.end() }
    }
    Box(
        modifier = modifier
            .size(48.dp)
            .then(
                if (!enabled) Modifier else Modifier.pointerInput(state, key) {
                    detectDragGestures(
                        onDragStart = {
                            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                            state.start(key)
                        },
                        onDrag = { change, amount ->
                            change.consume()
                            state.drag(amount.y)
                        },
                        onDragEnd = state::end,
                        onDragCancel = state::end,
                    )
                },
            ),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painterResource(R.drawable.settings_symbol_drag_indicator),
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = if (enabled) 1f else 0.38f),
        )
    }
}

/**
 * TalkBack's counterpart of dragging: "Mover para cima" and "Mover para baixo" as custom actions,
 * each offered only where the move is possible. Set them on the item's merged semantics node.
 */
@Composable
fun moveActions(onMoveUp: (() -> Unit)?, onMoveDown: (() -> Unit)?): List<CustomAccessibilityAction> {
    val up = stringResource(R.string.settings_move_up)
    val down = stringResource(R.string.settings_move_down)
    return buildList {
        if (onMoveUp != null) add(CustomAccessibilityAction(up) { onMoveUp(); true })
        if (onMoveDown != null) add(CustomAccessibilityAction(down) { onMoveDown(); true })
    }
}
