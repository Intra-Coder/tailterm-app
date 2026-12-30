package tech.intrador.tailterm.files

import java.time.Instant

/**
 * A file's size and whole-second modification time as SFTP reports them, plus a hash of its bytes
 * to detect edits that leave both attributes unchanged.
 */
data class FileVersion(val size: Long, val modifiedAt: Instant?, val sha256: String)

/** The line break a text file uses. */
enum class LineBreak(val chars: String) {
    LF("\n"),
    CRLF("\r\n"),
}

/**
 * How a text file's lines are written on the Machine: [lineBreak] after each line, and after the
 * last one only when [finalNewline] is true.
 */
data class TextFormat(val lineBreak: LineBreak, val finalNewline: Boolean)

/**
 * A text file read for editing.
 *
 * @property text The content as the editor shows it: every line break is `\n`, and the file's
 *   final line break, if any, is left out (it is [TextFormat.finalNewline]). A `\r` that is not
 *   part of a CRLF break stays in the text as a character.
 * @property version The file's version when it was read.
 * @property format How [RemoteFiles.saveText] writes the lines back.
 */
data class RemoteText(val text: String, val version: FileVersion, val format: TextFormat)

/**
 * Splits a file's [content] into the editor's text and its [TextFormat]. The line break is the
 * file's first one (LF when it has none); every CRLF becomes `\n` in the editor, and the final
 * line break is left out of the text.
 */
internal fun forEditor(content: String): Pair<String, TextFormat> {
    val firstLf = content.indexOf('\n')
    val lineBreak = if (firstLf > 0 && content[firstLf - 1] == '\r') LineBreak.CRLF else LineBreak.LF
    val body = when {
        content.endsWith("\r\n") -> content.dropLast(2)
        content.endsWith("\n") -> content.dropLast(1)
        else -> content
    }
    return body.replace("\r\n", "\n") to TextFormat(lineBreak, finalNewline = body.length != content.length)
}

/**
 * The file content for the editor's [text] written with [format]; the inverse of [forEditor].
 * Every `\n` is a line break; a `\r` is a character of its line and is kept, so a `\r` just
 * before a CRLF break (`\r\r\n`) survives a read and a save.
 */
internal fun forFile(text: String, format: TextFormat): String {
    val body = if (format.lineBreak == LineBreak.LF) text else text.replace("\n", format.lineBreak.chars)
    return if (format.finalNewline) body + format.lineBreak.chars else body
}
