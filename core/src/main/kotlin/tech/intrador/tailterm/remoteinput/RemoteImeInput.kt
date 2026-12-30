package tech.intrador.tailterm.remoteinput

import kotlin.math.abs

/** Special keys an Android IME can send through editor actions or key events. */
enum class RemoteImeKey { Enter, Backspace, Delete }

enum class RemoteImeKeyAction { Down, Up }

/**
 * Pure classifier for Android IME callbacks: committed text, composing text and regions, editor
 * actions, key events, surrounding deletes and text replacements. Committed text is sent once;
 * composition is held until committed, finished or replaced; line breaks are normalized so CRLF
 * sends one Return; deletes consume local composition (whole code points, never half surrogates)
 * before reaching remote keys, bounded per callback. A duplicate special key coming from a second
 * IME path for the same press is suppressed, while same-path repeats and explicit controls are
 * kept.
 */
class RemoteImeRouter(
    sink: RemoteInputSink,
    active: () -> Boolean = { true },
    private val nowMillis: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    private enum class Source { EditorAction, KeyEvent, DeleteSurrounding, Text, Control, Replace }

    private val keyboard = RemoteKeyboard(sink, active)

    /** Local composition replacing [composingBefore] characters already sent to the remote side. */
    private var composing: String? = null
    private var composingBefore = 0

    /** Already-sent characters marked as composing by setComposingRegion and not replaced yet. */
    private var region = 0

    private var lastSpecial: RemoteSpecialKey? = null
    private var lastSpecialSource: Source? = null
    private var lastSpecialAt: Long = Long.MIN_VALUE

    fun typeText(text: CharSequence) = keyboard.typeText(text)

    fun setComposingText(text: CharSequence) {
        val value = text.toString()
        if (composing == null) {
            composing = value
            composingBefore = region
            region = 0
        } else {
            composing = value
        }
    }

    /**
     * Marks already-sent text as composing. The previous composition is finished first, as the
     * Android editor contract requires, and the marked text itself is not sent again.
     */
    fun setComposingRegion(start: Int, end: Int) {
        finishComposingText()
        region = rangeLength(start, end)
    }

    /**
     * Android's replaceText: finishes composing text, replaces the requested range of already
     * sent text and commits the replacement text.
     */
    fun replaceText(start: Int, end: Int, text: CharSequence) {
        finishComposingText()
        val replaced = rangeLength(start, end)
        if (replaced > 0) {
            emitRepeated(RemoteSpecialKey.Backspace, Source.Replace, replaced, deduplicate = false)
        }
        sendCommittedText(text.toString())
    }

    /** Visible Enter/Backspace/Delete controls use the same editor semantics as the IME. */
    fun pressControlKey(key: RemoteSpecialKey) {
        when (key) {
            RemoteSpecialKey.Enter -> {
                finishComposingText()
                sendSpecial(RemoteSpecialKey.Enter, Source.Control, deduplicate = false)
            }

            RemoteSpecialKey.Backspace -> deleteSurrounding(1, 0, Source.Control, deduplicate = false)
            RemoteSpecialKey.Delete -> {
                if (composing.isNullOrEmpty()) deleteSurrounding(0, 1, Source.Control, deduplicate = false)
            }

            else -> keyboard.tap(key)
        }
    }

    fun commitText(text: CharSequence) {
        val committed = text.toString()
        val replaced = when {
            composing != null -> composingBefore
            region > 0 -> region
            else -> 0
        }
        composing = null
        composingBefore = 0
        region = 0
        if (replaced > 0) {
            emitRepeated(RemoteSpecialKey.Backspace, Source.Replace, replaced, deduplicate = false)
        }
        sendCommittedText(committed)
    }

    fun finishComposingText() {
        val pending = composing
        if (pending != null) {
            val replaced = composingBefore
            composing = null
            composingBefore = 0
            region = 0
            if (replaced > 0) {
                emitRepeated(RemoteSpecialKey.Backspace, Source.Replace, replaced, deduplicate = false)
            }
            sendCommittedText(pending)
        } else {
            region = 0
        }
    }

    fun deleteSurroundingText(beforeLength: Int, afterLength: Int) {
        deleteSurrounding(beforeLength, afterLength, Source.DeleteSurrounding, deduplicate = true)
    }

    fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int) {
        deleteSurroundingInCodePoints(beforeLength, afterLength, Source.DeleteSurrounding, deduplicate = true)
    }

    fun performEditorAction() {
        finishComposingText()
        sendSpecial(RemoteSpecialKey.Enter, Source.EditorAction)
    }

    fun keyEvent(key: RemoteImeKey, action: RemoteImeKeyAction) {
        if (action != RemoteImeKeyAction.Down) return
        when (key) {
            RemoteImeKey.Enter -> {
                finishComposingText()
                sendSpecial(RemoteSpecialKey.Enter, Source.KeyEvent)
            }

            RemoteImeKey.Backspace -> {
                val current = composing
                when {
                    current != null && current.isNotEmpty() -> composing = dropLastCodePoint(current)
                    current != null && composingBefore > 0 -> {
                        composingBefore -= 1
                        sendSpecial(RemoteSpecialKey.Backspace, Source.KeyEvent)
                    }

                    current == null && region > 0 -> {
                        region = (region - 1).coerceAtLeast(0)
                        sendSpecial(RemoteSpecialKey.Backspace, Source.KeyEvent)
                    }

                    else -> sendSpecial(RemoteSpecialKey.Backspace, Source.KeyEvent)
                }
            }

            RemoteImeKey.Delete -> {
                if (composing.isNullOrEmpty()) sendSpecial(RemoteSpecialKey.Delete, Source.KeyEvent)
            }
        }
    }

    fun clearComposition() {
        composing = null
        composingBefore = 0
        region = 0
    }

    private fun deleteSurrounding(
        beforeLength: Int,
        afterLength: Int,
        source: Source,
        deduplicate: Boolean,
    ) {
        var before = beforeLength.coerceAtLeast(0)
        val current = composing
        if (current != null && before > 0 && current.isNotEmpty()) {
            val (remaining, consumed) = removeCodeUnitsBefore(current, before)
            composing = remaining
            before -= consumed
        }
        emitSurroundingDelete(before, afterLength, source, deduplicate)
    }

    private fun deleteSurroundingInCodePoints(
        beforeLength: Int,
        afterLength: Int,
        source: Source,
        deduplicate: Boolean,
    ) {
        var before = beforeLength.coerceAtLeast(0)
        val current = composing
        if (current != null && before > 0 && current.isNotEmpty()) {
            val (remaining, consumed) = removeCodePointsBefore(current, before)
            composing = remaining
            before -= consumed
        }
        emitSurroundingDelete(before, afterLength, source, deduplicate)
    }

    private fun emitSurroundingDelete(beforeLength: Int, afterLength: Int, source: Source, deduplicate: Boolean) {
        var budget = MAX_REMOTE_DELETES
        val sendBefore = minOf(beforeLength.coerceAtLeast(0), budget)
        budget -= sendBefore
        if (sendBefore > 0) {
            if (composing != null) {
                composingBefore = (composingBefore - sendBefore).coerceAtLeast(0)
            } else if (region > 0) {
                region = (region - sendBefore).coerceAtLeast(0)
            }
        }
        val sendAfter = minOf(afterLength.coerceAtLeast(0), budget)
        emitRepeated(RemoteSpecialKey.Backspace, source, sendBefore, deduplicate)
        emitRepeated(RemoteSpecialKey.Delete, source, sendAfter, deduplicate)
    }

    private fun sendCommittedText(text: String) {
        if (text.isEmpty()) return
        val chunk = StringBuilder()
        fun flushChunk() {
            if (chunk.isNotEmpty()) {
                keyboard.typeText(chunk.toString())
                chunk.setLength(0)
            }
        }
        var index = 0
        while (index < text.length) {
            val codepoint = Character.codePointAt(text, index)
            index += Character.charCount(codepoint)
            when (codepoint) {
                '\r'.code -> {
                    if (index < text.length && text[index] == '\n') index++
                    flushChunk()
                    sendSpecial(RemoteSpecialKey.Enter, Source.Text)
                }

                '\n'.code -> {
                    flushChunk()
                    sendSpecial(RemoteSpecialKey.Enter, Source.Text)
                }

                else -> chunk.appendCodePoint(codepoint)
            }
        }
        flushChunk()
    }

    private fun emitRepeated(
        key: RemoteSpecialKey,
        source: Source,
        count: Int,
        deduplicate: Boolean,
    ) {
        if (count <= 0) return
        sendSpecial(key, source, deduplicate)
        repeat(count - 1) { sendSpecial(key, source, deduplicate = false) }
    }

    private fun sendSpecial(key: RemoteSpecialKey, source: Source, deduplicate: Boolean = true) {
        if (deduplicate) {
            val now = nowMillis()
            val previous = lastSpecial
            val previousSource = lastSpecialSource
            if (previous == key && previousSource != null && previousSource != source &&
                now - lastSpecialAt in 0..CROSS_SOURCE_DEDUP_MILLIS
            ) {
                return
            }
            lastSpecial = key
            lastSpecialSource = source
            lastSpecialAt = now
        }
        keyboard.tap(key)
    }

    private fun rangeLength(start: Int, end: Int): Int =
        abs(end.toLong() - start.toLong()).coerceAtMost(MAX_REMOTE_DELETES.toLong()).toInt()

    private fun removeCodeUnitsBefore(text: String, count: Int): Pair<String, Int> {
        if (count <= 0 || text.isEmpty()) return text to 0
        var end = text.length
        var remaining = count
        while (remaining > 0 && end > 0) {
            val codepoint = text.codePointBefore(end)
            val chars = Character.charCount(codepoint)
            end -= chars
            remaining = (remaining - chars).coerceAtLeast(0)
        }
        return text.substring(0, end) to (count - remaining)
    }

    private fun removeCodePointsBefore(text: String, count: Int): Pair<String, Int> {
        if (count <= 0 || text.isEmpty()) return text to 0
        var end = text.length
        var remaining = count
        while (remaining > 0 && end > 0) {
            end = text.offsetByCodePoints(end, -1)
            remaining--
        }
        return text.substring(0, end) to (count - remaining)
    }

    private fun dropLastCodePoint(text: String): String {
        if (text.isEmpty()) return text
        return text.substring(0, text.offsetByCodePoints(text.length, -1))
    }

    companion object {
        /**
         * A physical IME key may reach the editor through two callbacks (for example an editor
         * action and a key event). A second, different path for the same special key within this
         * window is the same press; same-path repeats (key repeat/delete calls) are never merged.
         */
        const val CROSS_SOURCE_DEDUP_MILLIS: Long = 50L

        /** Maximum remote delete keys emitted by one surrounding-delete or replacement call. */
        const val MAX_REMOTE_DELETES: Int = 64
    }
}
