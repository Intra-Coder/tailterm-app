package tech.intrador.tailterm.files

import org.jsoup.nodes.Entities

private val uriScheme = Regex("^[A-Za-z][A-Za-z0-9+.-]*:")

/**
 * The address a Markdown preview link asks the owner to open from a decoded [destination]: any
 * destination with a URI scheme (`https`, `mailto` and others), as written; null for a relative
 * one, which the preview never hands to another app.
 */
fun previewLinkAddress(destination: String): String? = destination.takeIf(uriScheme::containsMatchIn)

/** A link destination as the Markdown source writes it, `<…>` included, decoded once. */
fun markdownLinkDestination(written: CharSequence): String =
    written.toString().removeSurrounding("<", ">").decodeMarkdown()

private const val markdownEntityPattern = """&(?:[A-Za-z][A-Za-z0-9]*|#([0-9]{1,7})|#[xX]([0-9A-Fa-f]{1,6}));"""
private val markdownEntities = Regex(markdownEntityPattern)
private val markdownEscapesAndEntities = Regex("""$markdownEntityPattern|\\([!-/:-@\[-`{-~])""")

/**
 * Markdown text decoded once: its entities, and its backslash escapes unless [processEscapes] is
 * false (an autolink's). URI percent-escapes are left for the receiving app.
 */
fun CharSequence.decodeMarkdown(processEscapes: Boolean = true): String {
    val pattern = if (processEscapes) markdownEscapesAndEntities else markdownEntities
    return pattern.replace(this) { match ->
        if (processEscapes) match.groups[3]?.let { return@replace it.value }
        val codePoint = match.groups[1]?.value?.toInt() ?: match.groups[2]?.value?.toInt(16)
        when (codePoint) {
            // Look up the whole name and keep every code point without rescanning the replacement.
            null -> Entities.getByName(match.value.substring(1, match.value.lastIndex)).ifEmpty { match.value }
            0, in 0xD800..0xDFFF, in 0x110000..Int.MAX_VALUE -> "�"
            else -> String(Character.toChars(codePoint))
        }
    }
}
