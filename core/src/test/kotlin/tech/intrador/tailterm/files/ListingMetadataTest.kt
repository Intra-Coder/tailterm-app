package tech.intrador.tailterm.files

import java.time.Instant
import java.time.ZoneId
import java.util.Locale
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test

/** Sizes and times read in Brazilian format even when the phone's language is another one. */
class ListingMetadataTest {
    private val phoneLocale = Locale.getDefault()

    @Before
    fun phoneInEnglish() = Locale.setDefault(Locale.US)

    @After
    fun restoreLocale() = Locale.setDefault(phoneLocale)

    @Test
    fun aTimeReadsDayMonthFullYearAnd24Hours() {
        val at = Instant.parse("2026-12-25T02:07:59Z")

        assertEquals("24/12/2026 23:07", modifiedAtText(at, ZoneId.of("America/Sao_Paulo")))
    }

    @Test
    fun theSameInstantFollowsThePhonesTimeZone() {
        val at = Instant.parse("2026-01-02T03:04:00Z")

        assertEquals("02/01/2026 03:04", modifiedAtText(at, ZoneId.of("UTC")))
        assertEquals("01/01/2026 23:04", modifiedAtText(at, ZoneId.of("America/Manaus")))
    }

    @Test
    fun aSizeUsesTheLargestUnitThatFitsWithADecimalComma() {
        assertEquals(ReadableSize("0", SizeUnit.BYTES), readableSize(0))
        assertEquals(ReadableSize("1023", SizeUnit.BYTES), readableSize(1023))
        assertEquals(ReadableSize("1,0", SizeUnit.KIB), readableSize(1024))
        assertEquals(ReadableSize("4,0", SizeUnit.KIB), readableSize(4096))
        assertEquals(ReadableSize("1,0", SizeUnit.MIB), readableSize(1024 * 1024))
        assertEquals(ReadableSize("2,5", SizeUnit.MIB), readableSize(5 * 1024 * 1024 / 2))
    }

    @Test
    fun aSizeJustOverALimitNeverReadsAsTheLimit() {
        val justOver = 1024L * 1024 + 1

        assertEquals("1,0", readableSize(justOver).number)
        assertEquals(ReadableSize("1,1", SizeUnit.MIB), readableSizeAboveLimit(justOver))
        assertEquals(ReadableSize("1,1", SizeUnit.KIB), readableSizeAboveLimit(1025))
        assertEquals(ReadableSize("500", SizeUnit.BYTES), readableSizeAboveLimit(500))
    }
}
