package tech.intrador.tailterm.vnc

import java.io.InputStream

/** The local ARGB framebuffer, updated in place by Raw and CopyRect rectangles. */
internal class VncFramebuffer(
    val width: Int,
    val height: Int,
) {
    private val pixelCount = width * height
    private val pixels = IntArray(pixelCount) { OPAQUE_BLACK }
    private val rawChunk = ByteArray(RFB_RAW_CHUNK_PIXELS * 4)

    /** Pixels one FramebufferUpdate may write: four framebuffers, capped at 33,554,432 pixels. */
    val updatePixelBudget: Long =
        minOf(pixelCount.toLong() * RFB_UPDATE_PIXEL_FACTOR, RFB_MAX_UPDATE_PIXELS)

    fun isValidRect(x: Int, y: Int, width: Int, height: Int): Boolean =
        x >= 0 && y >= 0 && width > 0 && height > 0 &&
            x.toLong() + width <= this.width.toLong() &&
            y.toLong() + height <= this.height.toLong()

    /** Applies a true-colour 32-bpp little-endian Raw rectangle after bounds are validated. */
    fun applyRaw(input: InputStream, x: Int, y: Int, width: Int, height: Int) {
        val total = width * height
        var done = 0
        while (done < total) {
            val batch = minOf(total - done, RFB_RAW_CHUNK_PIXELS)
            RfbWire.readExact(input, rawChunk, 0, batch * 4)
            for (i in 0 until batch) {
                val linear = done + i
                val row = linear / width
                val column = linear - row * width
                val offset = i * 4
                val blue = rawChunk[offset].toInt() and 0xff
                val green = rawChunk[offset + 1].toInt() and 0xff
                val red = rawChunk[offset + 2].toInt() and 0xff
                pixels[(y + row) * this.width + (x + column)] =
                    OPAQUE_BLACK or blue or (green shl 8) or (red shl 16)
            }
            done += batch
        }
    }

    /** Copies a rectangle in place, choosing a row order that preserves overlapping regions. */
    fun applyCopyRect(dstX: Int, dstY: Int, width: Int, height: Int, srcX: Int, srcY: Int) {
        if (dstY > srcY) {
            for (row in height - 1 downTo 0) {
                copyRow(dstX, dstY + row, srcX, srcY + row, width)
            }
        } else {
            for (row in 0 until height) {
                copyRow(dstX, dstY + row, srcX, srcY + row, width)
            }
        }
    }

    private fun copyRow(dstX: Int, dstY: Int, srcX: Int, srcY: Int, width: Int) {
        val destination = dstY * this.width + dstX
        val source = srcY * this.width + srcX
        System.arraycopy(pixels, source, pixels, destination, width)
    }

    fun copyInto(destination: IntArray) {
        System.arraycopy(pixels, 0, destination, 0, pixelCount)
    }

    companion object {
        private const val OPAQUE_BLACK = 0xFF000000.toInt()
    }
}
