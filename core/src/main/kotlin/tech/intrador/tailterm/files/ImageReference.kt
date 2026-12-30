package tech.intrador.tailterm.files

import java.io.ByteArrayOutputStream
import tech.intrador.tailterm.files.RemotePath.childPath
import tech.intrador.tailterm.files.RemotePath.normalize
import tech.intrador.tailterm.files.RemotePath.parentOf

/** A URI scheme at the start of a reference, such as `http:`, `data:` or `file:`. */
private val URI_SCHEME = Regex("^[A-Za-z][A-Za-z0-9+.-]*:")

/**
 * Resolves an image [reference] written in the Markdown file at [markdownPath] to an absolute path
 * in the Machine's file namespace, or null when it must not be fetched.
 *
 * The two standard Markdown spellings of a name with spaces are understood: a destination in angle
 * brackets (`<my image.png>`) and percent-encoding (`my%20image.png`). Percent-decoding happens
 * before the scheme checks, so an encoded `//host` or `http:` is still refused.
 *
 * Web addresses and every other URI scheme are refused, including a scheme-relative `//host/path`,
 * so a preview can only reach files on the same Machine. A reference holding a NUL character,
 * literal or decoded from `%00`, is refused too: no file name holds one, and an SFTP server may
 * end the session over it. A relative reference resolves against the Markdown file's folder; `.`
 * and `..` are normalised, and one leading `/` makes it an absolute path on the Machine.
 */
internal fun resolveImagePath(markdownPath: String, reference: String): String? {
    val ref = normaliseReference(reference) ?: return null
    if ('\u0000' in ref) return null
    if (ref.startsWith("//")) return null
    if (URI_SCHEME.containsMatchIn(ref)) return null
    val base = if (ref.startsWith("/")) ref else childPath(parentOf(markdownPath), ref)
    return normalize(base)
}

/**
 * [reference] as a path: surrounding whitespace and one pair of angle brackets removed, then
 * percent-decoded as UTF-8. Null when nothing is left.
 */
private fun normaliseReference(reference: String): String? {
    val trimmed = reference.trim()
    val unwrapped = if (trimmed.length >= 2 && trimmed.startsWith("<") && trimmed.endsWith(">")) {
        trimmed.substring(1, trimmed.length - 1)
    } else {
        trimmed
    }
    val decoded = percentDecode(unwrapped).trim()
    return decoded.ifEmpty { null }
}

/**
 * Decodes `%XX` bytes in [value] and reads them as UTF-8. A `%` not followed by two hex digits is
 * a literal `%`. Other characters, including non-ASCII ones, are kept as they are.
 */
private fun percentDecode(value: String): String {
    val bytes = ByteArrayOutputStream()
    val plain = StringBuilder()
    fun flush() {
        if (plain.isNotEmpty()) {
            bytes.write(plain.toString().toByteArray(Charsets.UTF_8))
            plain.setLength(0)
        }
    }
    var index = 0
    while (index < value.length) {
        val char = value[index]
        val hex = if (char == '%' && index + 2 < value.length) {
            val high = Character.digit(value[index + 1], 16)
            val low = Character.digit(value[index + 2], 16)
            if (high >= 0 && low >= 0) (high shl 4) or low else -1
        } else {
            -1
        }
        if (hex >= 0) {
            flush()
            bytes.write(hex)
            index += 3
        } else {
            plain.append(char)
            index++
        }
    }
    flush()
    return String(bytes.toByteArray(), Charsets.UTF_8)
}
