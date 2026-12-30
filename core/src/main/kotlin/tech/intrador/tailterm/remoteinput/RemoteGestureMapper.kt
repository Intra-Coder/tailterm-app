package tech.intrador.tailterm.remoteinput

import kotlin.math.hypot

/**
 * Turns touch samples into RFB pointer input and local viewport changes: one finger taps or drags
 * with the left button, two fingers pinch and pan locally, and wheel steps go to the mapped point.
 * Pointer ids are stable for the life of a gesture; all methods run on the UI thread.
 */
class RemoteGestureMapper(
    private val sink: RemoteInputSink,
    private val viewport: () -> RemoteViewport?,
    private val onViewportChange: (RemoteViewport) -> Unit = {},
    private val active: () -> Boolean = { true },
    private val touchSlop: Float = DEFAULT_TOUCH_SLOP,
) {
    private data class Position(val x: Float, val y: Float)

    private data class TransformStart(
        val id1: Long,
        val id2: Long,
        val initialViewport: RemoteViewport,
        val midX: Float,
        val midY: Float,
        val distance: Float,
    )

    private enum class Mode { Idle, Single, Drag, Transform, AwaitRelease }

    private var mode = Mode.Idle
    private val pressed = LinkedHashMap<Long, Position>()
    private var primaryId = 0L
    private var downX = 0f
    private var downY = 0f
    private var lastX = 0f
    private var lastY = 0f
    private var lastPixel: FramePixel? = null
    private var transform: TransformStart? = null

    fun pointerDown(id: Long, x: Float, y: Float) {
        if (!active()) {
            reset()
            return
        }
        pressed[id] = Position(x, y)
        when {
            pressed.size == 1 -> {
                mode = Mode.Single
                primaryId = id
                downX = x
                downY = y
                lastX = x
                lastY = y
                lastPixel = null
            }

            pressed.size == 2 && (mode == Mode.Single || mode == Mode.Drag) -> {
                if (mode == Mode.Drag) releaseDrag()
                beginTransform()
            }

            else -> {
                if (mode == Mode.Drag) releaseDrag()
                transform = null
                mode = Mode.AwaitRelease
            }
        }
    }

    fun pointerMove(id: Long, x: Float, y: Float) {
        if (!active()) {
            reset()
            return
        }
        if (id !in pressed) return
        pressed[id] = Position(x, y)
        when (mode) {
            Mode.Single -> {
                val dx = x - downX
                val dy = y - downY
                if (dx * dx + dy * dy > touchSlop * touchSlop) {
                    val start = viewport()?.screenToPixel(downX, downY)
                    if (start == null) {
                        mode = Mode.AwaitRelease
                    } else {
                        sink.pointer(start.x, start.y, RemoteButtons.LEFT)
                        val moved = viewport()?.screenToPixelClamped(x, y) ?: start
                        sink.pointer(moved.x, moved.y, RemoteButtons.LEFT)
                        lastPixel = moved
                        lastX = x
                        lastY = y
                        mode = Mode.Drag
                    }
                }
            }

            Mode.Drag -> {
                val pixel = viewport()?.screenToPixelClamped(x, y) ?: return
                sink.pointer(pixel.x, pixel.y, RemoteButtons.LEFT)
                lastPixel = pixel
                lastX = x
                lastY = y
            }

            Mode.Transform -> updateTransform()

            Mode.Idle, Mode.AwaitRelease -> Unit
        }
    }

    fun pointerUp(id: Long, x: Float, y: Float) {
        if (!active()) {
            reset()
            return
        }
        if (id !in pressed) return
        pressed.remove(id)
        when (mode) {
            Mode.Single -> {
                if (id == primaryId) {
                    val pixel = viewport()?.screenToPixel(downX, downY)
                    if (pixel != null) {
                        sink.pointer(pixel.x, pixel.y, RemoteButtons.LEFT)
                        sink.pointer(pixel.x, pixel.y, 0)
                    }
                    reset()
                }
            }

            Mode.Drag -> {
                if (id == primaryId) {
                    lastX = x
                    lastY = y
                    releaseDrag()
                    reset()
                }
            }

            Mode.Transform -> {
                transform = null
                mode = if (pressed.isEmpty()) Mode.Idle else Mode.AwaitRelease
            }

            Mode.AwaitRelease -> {
                if (pressed.isEmpty()) reset()
            }

            Mode.Idle -> Unit
        }
    }

    /** Ends an interrupted gesture, releasing a held remote button. */
    fun cancel() {
        if (mode == Mode.Drag && active()) releaseDrag()
        reset()
    }

    /** Sends wheel [steps] at view position ([x], [y]): positive down, negative up. */
    fun scroll(x: Float, y: Float, steps: Int) {
        if (!active() || steps == 0 || steps == Int.MIN_VALUE) return
        val pixel = viewport()?.screenToPixel(x, y) ?: return
        val button = if (steps > 0) RemoteButtons.WHEEL_DOWN else RemoteButtons.WHEEL_UP
        repeat(kotlin.math.abs(steps)) {
            sink.pointer(pixel.x, pixel.y, button)
            sink.pointer(pixel.x, pixel.y, 0)
        }
    }

    private fun beginTransform() {
        val entries = pressed.entries.toList()
        if (entries.size < 2) {
            mode = Mode.AwaitRelease
            return
        }
        val (id1, p1) = entries[0]
        val (id2, p2) = entries[1]
        val current = viewport()
        if (current == null) {
            mode = Mode.AwaitRelease
            return
        }
        transform = TransformStart(
            id1 = id1,
            id2 = id2,
            initialViewport = current,
            midX = (p1.x + p2.x) / 2f,
            midY = (p1.y + p2.y) / 2f,
            distance = hypot(p1.x - p2.x, p1.y - p2.y),
        )
        mode = Mode.Transform
    }

    private fun updateTransform() {
        val start = transform ?: return
        val p1 = pressed[start.id1] ?: return
        val p2 = pressed[start.id2] ?: return
        val midX = (p1.x + p2.x) / 2f
        val midY = (p1.y + p2.y) / 2f
        val distance = hypot(p1.x - p2.x, p1.y - p2.y)
        val factor = if (start.distance > 0.001f) distance / start.distance else 1f
        val zoomed = start.initialViewport.zoomed(factor, start.midX, start.midY)
        val moved = zoomed.pannedBy(midX - start.midX, midY - start.midY)
        onViewportChange(moved)
    }

    private fun releaseDrag() {
        val pixel = viewport()?.screenToPixelClamped(lastX, lastY) ?: lastPixel ?: return
        sink.pointer(pixel.x, pixel.y, 0)
        lastPixel = null
    }

    private fun reset() {
        mode = Mode.Idle
        pressed.clear()
        transform = null
        lastPixel = null
    }

    companion object {
        const val DEFAULT_TOUCH_SLOP: Float = 8f
    }
}
