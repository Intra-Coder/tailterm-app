package tech.intrador.tailterm.remoteinput

import kotlin.math.floor
import kotlin.math.min

/** A point in framebuffer coordinates; fractional until sent as a pixel. */
data class FramePoint(val x: Float, val y: Float)

/** A framebuffer pixel, zero-based from the top-left corner. */
data class FramePixel(val x: Int, val y: Int)

/**
 * The mapping between the remote framebuffer and the view showing it: [scale] is view pixels per
 * framebuffer pixel and [offsetX]/[offsetY] place the framebuffer's top-left corner in the view.
 */
data class RemoteViewport(
    val viewWidth: Float,
    val viewHeight: Float,
    val frameWidth: Int,
    val frameHeight: Int,
    val scale: Float,
    val offsetX: Float,
    val offsetY: Float,
) {
    /** The scale at which the whole framebuffer fits the view. */
    val fitScale: Float
        get() = min(viewWidth / frameWidth, viewHeight / frameHeight)

    /** The framebuffer point under view position ([x], [y]), or null outside the image. */
    fun screenToFrame(x: Float, y: Float): FramePoint? {
        if (!x.isFinite() || !y.isFinite() || scale <= 0f) return null
        val fx = (x - offsetX) / scale
        val fy = (y - offsetY) / scale
        if (!fx.isFinite() || !fy.isFinite()) return null
        if (fx < 0f || fy < 0f || fx >= frameWidth.toFloat() || fy >= frameHeight.toFloat()) return null
        return FramePoint(fx, fy)
    }

    /** The framebuffer pixel under view position ([x], [y]), or null outside the image. */
    fun screenToPixel(x: Float, y: Float): FramePixel? {
        val point = screenToFrame(x, y) ?: return null
        return FramePixel(floor(point.x).toInt(), floor(point.y).toInt())
    }

    /** The framebuffer pixel under ([x], [y]), clamped to the image for a drag that left it. */
    fun screenToPixelClamped(x: Float, y: Float): FramePixel {
        if (scale <= 0f) return FramePixel(0, 0)
        val rawX = (x - offsetX) / scale
        val rawY = (y - offsetY) / scale
        val fx = if (rawX.isFinite()) rawX else 0f
        val fy = if (rawY.isFinite()) rawY else 0f
        return FramePixel(
            floor(fx).toInt().coerceIn(0, frameWidth - 1),
            floor(fy).toInt().coerceIn(0, frameHeight - 1),
        )
    }

    /** Zooms by [factor] keeping the frame point under ([focusX], [focusY]) in place. */
    fun zoomed(factor: Float, focusX: Float, focusY: Float): RemoteViewport {
        if (!factor.isFinite() || factor <= 0f || scale <= 0f) return this
        val fit = fitScale
        val newScale = (scale * factor).coerceIn(fit, fit * MAX_ZOOM)
        val frameX = (focusX - offsetX) / scale
        val frameY = (focusY - offsetY) / scale
        val newOffsetX = focusX - frameX * newScale
        val newOffsetY = focusY - frameY * newScale
        return bounded(viewWidth, viewHeight, newScale, newOffsetX, newOffsetY)
    }

    /** Moves the image by ([dx], [dy]) view pixels, clamped to its bounds. */
    fun pannedBy(dx: Float, dy: Float): RemoteViewport {
        if (!dx.isFinite() || !dy.isFinite()) return this
        return bounded(viewWidth, viewHeight, scale, offsetX + dx, offsetY + dy)
    }

    /** Refits the mapping after the view changed size (rotation, keyboard), keeping the centre. */
    fun resized(newViewWidth: Float, newViewHeight: Float): RemoteViewport {
        if (!newViewWidth.isFinite() || !newViewHeight.isFinite()) return this
        if (newViewWidth <= 0f || newViewHeight <= 0f) return this
        if (newViewWidth == viewWidth && newViewHeight == viewHeight) return this
        if (scale <= 0f) return fit(frameWidth, frameHeight, newViewWidth, newViewHeight)
        val oldFit = fitScale
        val relativeZoom = scale / oldFit
        val frameCentreX = (viewWidth / 2f - offsetX) / scale
        val frameCentreY = (viewHeight / 2f - offsetY) / scale
        val newFit = min(newViewWidth / frameWidth, newViewHeight / frameHeight)
        val newScale = (newFit * relativeZoom).coerceIn(newFit, newFit * MAX_ZOOM)
        val newOffsetX = newViewWidth / 2f - frameCentreX * newScale
        val newOffsetY = newViewHeight / 2f - frameCentreY * newScale
        return bounded(newViewWidth, newViewHeight, newScale, newOffsetX, newOffsetY)
    }

    private fun bounded(
        width: Float,
        height: Float,
        newScale: Float,
        x: Float,
        y: Float,
    ): RemoteViewport {
        val scaledWidth = frameWidth * newScale
        val scaledHeight = frameHeight * newScale
        val clampedX = if (scaledWidth <= width) (width - scaledWidth) / 2f else x.coerceIn(width - scaledWidth, 0f)
        val clampedY = if (scaledHeight <= height) (height - scaledHeight) / 2f else y.coerceIn(height - scaledHeight, 0f)
        return copy(
            viewWidth = width,
            viewHeight = height,
            scale = newScale,
            offsetX = clampedX,
            offsetY = clampedY,
        )
    }

    companion object {
        const val MAX_ZOOM: Float = 8f

        /** The initial mapping: the whole framebuffer fits, centred, at zoom 1. */
        fun fit(frameWidth: Int, frameHeight: Int, viewWidth: Float, viewHeight: Float): RemoteViewport {
            require(frameWidth > 0 && frameHeight > 0) { "framebuffer must not be empty" }
            require(viewWidth > 0f && viewHeight > 0f) { "view must not be empty" }
            val scale = min(viewWidth / frameWidth, viewHeight / frameHeight)
            val offsetX = (viewWidth - frameWidth * scale) / 2f
            val offsetY = (viewHeight - frameHeight * scale) / 2f
            return RemoteViewport(viewWidth, viewHeight, frameWidth, frameHeight, scale, offsetX, offsetY)
        }
    }
}
