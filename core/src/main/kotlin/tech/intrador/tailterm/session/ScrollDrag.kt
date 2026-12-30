package tech.intrador.tailterm.session

/**
 * One finger's drag over a terminal drawn [widthPixels] by [heightPixels] with [size]'s cells, for a
 * [session] that takes scrolling: each row of travel scrolls it one row. Content follows the finger,
 * so dragging down reaches older content.
 */
class ScrollDrag(
    private val session: Session,
    private val size: WindowSize,
    private val widthPixels: Int,
    private val heightPixels: Int,
) {
    private var travel = 0f

    /** The finger, now at [x], [y], moved [dy] pixels down (up when negative). */
    fun move(x: Float, y: Float, dy: Float) {
        if (widthPixels <= 0 || heightPixels <= 0) return
        travel += dy
        val rowHeight = heightPixels.toFloat() / size.rows
        val rows = (travel / rowHeight).toInt()
        if (rows == 0) return
        travel -= rows * rowHeight
        session.scroll(
            rows,
            column = (x * size.columns / widthPixels).toInt().coerceIn(0, size.columns - 1),
            row = (y / rowHeight).toInt().coerceIn(0, size.rows - 1),
        )
    }
}
