package tech.intrador.tailterm.files

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.ceil

/** The unit a [ReadableSize] counts in; the screen supplies its written form. */
enum class SizeUnit { BYTES, KIB, MIB }

/** A size as the owner reads it: [number] in Brazilian format ("4,0"), counted in [unit]. */
data class ReadableSize(val number: String, val unit: SizeUnit)

/** [size] in bytes, to the nearest tenth of the largest unit it fills. */
fun readableSize(size: Long): ReadableSize = readableSize(size) { it }

/**
 * [size] for a message that sets it against a limit it exceeds: rounded up to the tenth shown, not
 * to the nearest, so a file just over 1 MiB reads "1,1 MiB" and never "1,0 MiB" next to a limit
 * of 1 MiB.
 */
fun readableSizeAboveLimit(size: Long): ReadableSize = readableSize(size) { ceil(it * 10) / 10 }

private fun readableSize(size: Long, round: (Double) -> Double): ReadableSize = when {
    size < KIB -> ReadableSize(size.toString(), SizeUnit.BYTES)
    size < MIB -> ReadableSize(tenths(round(size / KIB.toDouble())), SizeUnit.KIB)
    else -> ReadableSize(tenths(round(size / MIB.toDouble())), SizeUnit.MIB)
}

private fun tenths(value: Double): String = String.format(BRAZIL, "%.1f", value)

/**
 * [at] as a Brazilian date and time ("24/12/2026 23:07") in [zone]. The pattern is fixed, not the
 * phone's locale style, whose short year and 12-hour clock would change the line from phone to phone.
 */
fun modifiedAtText(at: Instant, zone: ZoneId): String = MODIFIED_AT.format(at.atZone(zone))

private const val KIB = 1024L
private const val MIB = KIB * 1024
private val BRAZIL: Locale = Locale.forLanguageTag("pt-BR")
private val MODIFIED_AT: DateTimeFormatter = DateTimeFormatter.ofPattern("dd/MM/yyyy HH:mm", BRAZIL)
