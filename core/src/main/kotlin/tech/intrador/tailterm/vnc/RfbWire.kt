package tech.intrador.tailterm.vnc

import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream

internal const val RFB_PROTOCOL_VERSION_LENGTH = 12
internal const val RFB_MAX_FRAMEBUFFER_SIDE = 8192
internal const val RFB_MAX_FRAMEBUFFER_PIXELS = 8_388_608L
internal const val RFB_MAX_NAME_LENGTH = 4096L
internal const val RFB_MAX_CUT_TEXT_LENGTH = 65_536L
internal const val RFB_MAX_UPDATE_PIXELS = 33_554_432L
internal const val RFB_UPDATE_PIXEL_FACTOR = 4L
internal const val RFB_RAW_CHUNK_PIXELS = 4096

internal const val RFB_CLIENT_FRAMEBUFFER_UPDATE = 3
internal const val RFB_CLIENT_KEY_EVENT = 4
internal const val RFB_CLIENT_POINTER_EVENT = 5

internal const val RFB_SERVER_FRAMEBUFFER_UPDATE = 0
internal const val RFB_SERVER_SET_COLOR_MAP_ENTRIES = 1
internal const val RFB_SERVER_BELL = 2
internal const val RFB_SERVER_SERVER_CUT_TEXT = 3

internal class RfbProtocolException(val detail: String) : Exception(detail)

/** A controlled close reason raised while parsing RFB. */
internal class VncClosedReasonException(val reason: VncCloseReason) : Exception()

internal enum class RfbSecurityStyle { V33, V37, V38 }

internal data class RfbVersionNegotiation(val reply: String, val style: RfbSecurityStyle)

/** Bounded RFB wire reading and the exact client messages Tailterm sends. */
internal object RfbWire {
    fun readExact(input: InputStream, buffer: ByteArray, offset: Int = 0, length: Int = buffer.size - offset) {
        if (length == 0) return
        var read = 0
        while (read < length) {
            val count = input.read(buffer, offset + read, length - read)
            if (count < 0) throw EOFException("truncated RFB message")
            read += count
        }
    }

    fun readU8(input: InputStream): Int = readUnsignedByte(input)

    fun readU16(input: InputStream): Int = (readUnsignedByte(input) shl 8) or readUnsignedByte(input)

    fun readU32(input: InputStream): Long =
        (readUnsignedByte(input).toLong() shl 24) or
            (readUnsignedByte(input).toLong() shl 16) or
            (readUnsignedByte(input).toLong() shl 8) or
            readUnsignedByte(input).toLong()

    fun readS32(input: InputStream): Int = readU32(input).toInt()

    fun discardExact(input: InputStream, count: Long) {
        var left = count
        if (left <= 0) return
        val buffer = ByteArray(minOf(left, 8192L).toInt())
        while (left > 0) {
            val chunk = minOf(left, buffer.size.toLong()).toInt()
            readExact(input, buffer, 0, chunk)
            left -= chunk
        }
    }

    /** Negotiates the reply and security style from the server's 12-byte ProtocolVersion. */
    fun negotiateVersion(version: ByteArray): RfbVersionNegotiation {
        if (version.size != RFB_PROTOCOL_VERSION_LENGTH ||
            version[0] != 'R'.code.toByte() ||
            version[1] != 'F'.code.toByte() ||
            version[2] != 'B'.code.toByte() ||
            version[3] != ' '.code.toByte() ||
            version[7] != '.'.code.toByte() ||
            version[11] != '\n'.code.toByte()
        ) {
            throw RfbProtocolException("versão RFB inválida")
        }
        val major = parseThreeDigits(version, 4, 6)
            ?: throw RfbProtocolException("versão RFB inválida")
        val minor = parseThreeDigits(version, 8, 10)
            ?: throw RfbProtocolException("versão RFB inválida")
        if (major != 3) throw VncClosedReasonException(VncCloseReason.UnsupportedVersion)
        return when (minor) {
            889 -> RfbVersionNegotiation("RFB 003.008\n", RfbSecurityStyle.V38)
            8 -> RfbVersionNegotiation("RFB 003.008\n", RfbSecurityStyle.V38)
            7 -> RfbVersionNegotiation("RFB 003.007\n", RfbSecurityStyle.V37)
            else -> RfbVersionNegotiation("RFB 003.003\n", RfbSecurityStyle.V33)
        }
    }

    private fun parseThreeDigits(bytes: ByteArray, from: Int, to: Int): Int? {
        var value = 0
        for (i in from..to) {
            val digit = bytes[i].toInt() and 0xff
            if (digit !in '0'.code..'9'.code) return null
            value = value * 10 + (digit - '0'.code)
        }
        return value
    }

    /** True when a ServerInit pixel format is true-color with valid channel maxima and shifts. */
    fun isValidServerPixelFormat(bytes: ByteArray): Boolean {
        if (bytes.size != 16) return false
        val bitsPerPixel = bytes[0].toInt() and 0xff
        val depth = bytes[1].toInt() and 0xff
        val bigEndian = bytes[2].toInt() and 0xff
        val trueColor = bytes[3].toInt() and 0xff
        if (bitsPerPixel !in setOf(8, 16, 24, 32)) return false
        if (depth !in 1..bitsPerPixel) return false
        if (bigEndian !in 0..1) return false
        if (trueColor != 1) return false
        val redMax = ((bytes[4].toInt() and 0xff) shl 8) or (bytes[5].toInt() and 0xff)
        val greenMax = ((bytes[6].toInt() and 0xff) shl 8) or (bytes[7].toInt() and 0xff)
        val blueMax = ((bytes[8].toInt() and 0xff) shl 8) or (bytes[9].toInt() and 0xff)
        val redShift = bytes[10].toInt() and 0xff
        val greenShift = bytes[11].toInt() and 0xff
        val blueShift = bytes[12].toInt() and 0xff
        return validChannel(redMax, redShift, bitsPerPixel) &&
            validChannel(greenMax, greenShift, bitsPerPixel) &&
            validChannel(blueMax, blueShift, bitsPerPixel)
    }

    private fun validChannel(max: Int, shift: Int, bitsPerPixel: Int): Boolean {
        if (max <= 0) return false
        val bits = 32 - Integer.numberOfLeadingZeros(max)
        return shift in 0 until bitsPerPixel && shift + bits <= bitsPerPixel
    }

    fun securityChoice(type: Int): ByteArray = byteArrayOf(type.toByte())

    fun clientInit(shared: Boolean = true): ByteArray = byteArrayOf(if (shared) 1 else 0)

    fun setPixelFormat(): ByteArray = ByteArrayOutputStream().apply {
        write(0) // message-type
        write(0) // padding
        writeU16(0) // padding
        write(32) // bits-per-pixel
        write(24) // depth
        write(0) // little-endian-flag
        write(1) // true-colour-flag
        writeU16(255) // red-max
        writeU16(255) // green-max
        writeU16(255) // blue-max
        write(16) // red-shift
        write(8) // green-shift
        write(0) // blue-shift
        write(0); write(0); write(0) // padding
    }.toByteArray()

    fun setEncodings(encodings: IntArray): ByteArray = ByteArrayOutputStream().apply {
        write(2) // message-type
        write(0) // padding
        writeU16(encodings.size)
        encodings.forEach { writeS32(it) }
    }.toByteArray()

    fun framebufferUpdateRequest(incremental: Boolean, x: Int, y: Int, width: Int, height: Int): ByteArray =
        ByteArrayOutputStream().apply {
            write(RFB_CLIENT_FRAMEBUFFER_UPDATE)
            write(if (incremental) 1 else 0)
            writeU16(x)
            writeU16(y)
            writeU16(width)
            writeU16(height)
        }.toByteArray()

    fun pointerEvent(buttons: Int, x: Int, y: Int): ByteArray = ByteArrayOutputStream().apply {
        write(RFB_CLIENT_POINTER_EVENT)
        write(buttons)
        writeU16(x)
        writeU16(y)
    }.toByteArray()

    fun keyEvent(keysym: Int, pressed: Boolean): ByteArray = ByteArrayOutputStream().apply {
        write(RFB_CLIENT_KEY_EVENT)
        write(if (pressed) 1 else 0)
        writeU16(0)
        writeU32(keysym.toLong() and 0xffff_ffffL)
    }.toByteArray()

    private fun readUnsignedByte(input: InputStream): Int {
        val value = input.read()
        if (value < 0) throw EOFException("truncated RFB message")
        return value
    }

    private fun ByteArrayOutputStream.writeU16(value: Int) {
        write((value ushr 8) and 0xff)
        write(value and 0xff)
    }

    private fun ByteArrayOutputStream.writeU32(value: Long) {
        write(((value ushr 24) and 0xff).toInt())
        write(((value ushr 16) and 0xff).toInt())
        write(((value ushr 8) and 0xff).toInt())
        write((value and 0xff).toInt())
    }

    private fun ByteArrayOutputStream.writeS32(value: Int) {
        writeU32(value.toLong() and 0xffff_ffffL)
    }
}
