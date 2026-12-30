package tech.intrador.tailterm.files

import com.ibm.icu.lang.UCharacter
import com.ibm.icu.lang.UCharacterCategory
import com.ibm.icu.text.CollationKey
import com.ibm.icu.text.Collator
import com.ibm.icu.text.RuleBasedCollator
import com.ibm.icu.util.ULocale

/**
 * The listing's one order for names: ICU4J's pt-BR collator (CLDR's root collation, which CLDR
 * uses for Portuguese unchanged) at primary strength, so case and accents are no difference in
 * any script, with numeric ordering, so a run of decimal digits of any script (`gc=Nd`) counts
 * by its value and leading zeros are padding. ICU4J is a pinned dependency, not the platform's
 * ICU, so tests and every phone read names alike. Names primary-equal under the collator fall to
 * exact text, so no two distinct names compare equal and the order is total and stable.
 *
 * Names compare by their ICU sort keys, one per entry, never by `Collator.compare`: ICU 79.1's
 * `compare` skips a shared prefix and restarts its numeric reading in the middle of a digit run
 * that holds a supplementary digit (`1𝟎` before `1e`, `1e` before `9`, `9` before `1𝟎`), while a
 * sort key reads each name whole, so comparing keys is a transitive order.
 *
 * ICU weighs a digit run 254 digits at a time and skips leading zeros again at every segment
 * (`CollationIterator::appendNumericCEs`), so runs longer than that would not compare by value;
 * a listing that holds one keys every name by [byValue] instead.
 */
private val LISTING_COLLATOR: Collator by lazy {
    (Collator.getInstance(ULocale.forLanguageTag("pt-BR")) as RuleBasedCollator).apply {
        strength = Collator.PRIMARY
        numericCollation = true
    }.freeze()
}

/** The most significant digits ICU's numeric collation weighs as one value. */
private const val ICU_NUMERIC_SEGMENT = 254

/**
 * [items] in the listing order: [first] ones before the others, then by name ([nameOf]) under
 * the collator, then by exact text. Each name gets its sort key once. When any name holds a
 * digit run longer than ICU weighs as one value, every name is keyed by [byValue], which orders
 * shorter runs exactly as ICU does, so keys of one listing always share one encoding.
 */
internal fun <T> inListingOrder(items: List<T>, first: (T) -> Boolean, nameOf: (T) -> String): List<T> {
    val longRuns = items.any { hasLongDigitRun(nameOf(it)) }
    class Keyed(val item: T, val first: Boolean, val name: String, val key: CollationKey)
    return items
        .map {
            val name = nameOf(it)
            Keyed(it, first(it), name, LISTING_COLLATOR.getCollationKey(if (longRuns) byValue(name) else name))
        }
        .sortedWith(compareByDescending<Keyed> { it.first }.thenBy { it.key }.thenBy { it.name })
        .map { it.item }
}

/** Whether [name] holds a digit run with more significant digits than ICU weighs as one value. */
private fun hasLongDigitRun(name: String): Boolean {
    var significant = 0
    var index = 0
    while (index < name.length) {
        val codePoint = name.codePointAt(index)
        if (isDigit(codePoint)) {
            if (significant > 0 || UCharacter.digit(codePoint, 10) != 0) significant++
            if (significant > ICU_NUMERIC_SEGMENT) return true
        } else {
            significant = 0
        }
        index += Character.charCount(codePoint)
    }
    return false
}

/**
 * [name] with each digit run rewritten so that ICU, weighing 254 digits at a time, still orders
 * runs of any length by value: the run's significant digits `D` (`s` of them) become one segment
 * `1` + `s` zero-padded to 253 digits, then `D` in segments of `1` + 253 digits, the last one
 * shorter. Every segment starts with `1`, so ICU skips no zero inside the run and its segments
 * line up with these: the first decides by the count of significant digits, the next by the
 * digits themselves. Values and everything around the runs keep ICU's own weights, so for runs
 * ICU weighs whole this order is ICU's.
 */
private fun byValue(name: String): String {
    val out = StringBuilder(name.length + 2 * ICU_NUMERIC_SEGMENT)
    val digits = StringBuilder()
    fun flush() {
        if (digits.isEmpty()) return
        val firstSignificant = digits.indexOfFirst { it != '0' }.let { if (it < 0) digits.length - 1 else it }
        val significant = digits.substring(firstSignificant)
        out.append('1').append(significant.length.toString().padStart(ICU_NUMERIC_SEGMENT - 1, '0'))
        significant.chunked(ICU_NUMERIC_SEGMENT - 1).forEach { out.append('1').append(it) }
        digits.setLength(0)
    }
    var index = 0
    while (index < name.length) {
        val codePoint = name.codePointAt(index)
        if (isDigit(codePoint)) {
            digits.append('0' + UCharacter.digit(codePoint, 10))
        } else {
            flush()
            out.appendCodePoint(codePoint)
        }
        index += Character.charCount(codePoint)
    }
    flush()
    return out.toString()
}

/** A decimal digit of any script, as ICU's numeric collation reads one (`[:Nd:]`). */
private fun isDigit(codePoint: Int): Boolean =
    UCharacter.getType(codePoint) == UCharacterCategory.DECIMAL_DIGIT_NUMBER.toInt()
