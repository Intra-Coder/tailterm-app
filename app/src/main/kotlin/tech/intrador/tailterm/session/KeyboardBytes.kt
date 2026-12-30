package tech.intrador.tailterm.session

/*
 * Termlib 0.4.0 does not deliver keyboard output on the caller's thread: key events, IME text
 * and pasteText all run on its command queue and post their bytes to a Handler. Any state set
 * when a key is typed and read when its bytes arrive can be raced by other queued input, so the
 * encoding below depends only on the bytes, and Paste cannot produce the bytes it rewrites.
 */

private const val ESC: Byte = 0x1b

/**
 * Rewrites libvterm's Ctrl key reports (`CSI <codepoint> ; 5 u`, or `; 7 u` with Alt) into the
 * legacy xterm control bytes that shells expect, such as `0x03` for Ctrl with `C` or `c`.
 * Code points without a legacy control byte keep their CSI u form.
 *
 * In this stream only libvterm's key encoder produces that sequence: its replies to the remote
 * never end in `u`, and [Session.requestPaste] removes ESC from pasted text.
 */
internal fun legacyCtrlKeys(bytes: ByteArray): ByteArray {
    if (ESC !in bytes) return bytes
    val out = java.io.ByteArrayOutputStream(bytes.size)
    var i = 0
    while (i < bytes.size) {
        val report = ctrlReportAt(bytes, i)
        if (report == null) {
            out.write(bytes[i].toInt())
            i++
        } else {
            if (report.alt) out.write(ESC.toInt())
            out.write(report.control)
            i = report.end
        }
    }
    return out.toByteArray()
}

private class CtrlReport(val control: Int, val alt: Boolean, val end: Int)

private fun ctrlReportAt(bytes: ByteArray, start: Int): CtrlReport? {
    if (bytes[start] != ESC || bytes.getOrNull(start + 1) != '['.code.toByte()) return null
    var i = start + 2
    var codepoint = 0
    // Legacy control bytes exist only for ASCII code points, so longer numbers never match.
    while (i < bytes.size && bytes[i] in '0'.code.toByte()..'9'.code.toByte() && i - start < 5) {
        codepoint = codepoint * 10 + (bytes[i] - '0'.code.toByte())
        i++
    }
    if (i == start + 2 || i + 2 >= bytes.size) return null
    if (bytes[i] != ';'.code.toByte() || bytes[i + 2] != 'u'.code.toByte()) return null
    val alt = when (bytes[i + 1]) {
        '5'.code.toByte() -> false
        '7'.code.toByte() -> true
        else -> return null
    }
    val control = legacyControl(codepoint) ?: return null
    return CtrlReport(control, alt, i + 3)
}

private fun legacyControl(codepoint: Int): Int? = when (codepoint) {
    in 'A'.code..'Z'.code, in 'a'.code..'z'.code,
    '@'.code, '['.code, '\\'.code, ']'.code, '^'.code, '_'.code -> codepoint and 0x1f
    ' '.code -> 0
    '?'.code -> 0x7f
    else -> null
}
