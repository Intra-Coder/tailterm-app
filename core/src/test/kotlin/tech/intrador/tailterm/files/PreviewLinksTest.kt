package tech.intrador.tailterm.files

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What address a Markdown preview link asks the owner to open, from the destination as written. */
class PreviewLinksTest {
    private fun addressOf(written: String): String? = previewLinkAddress(markdownLinkDestination(written))

    @Test
    fun anOrdinaryWebDestinationIsOfferedAsWritten() {
        assertEquals("https://example.com/notes?page=2#top", addressOf("https://example.com/notes?page=2#top"))
        assertEquals("http://example.com/", addressOf("http://example.com/"))
        // A bracketed destination may hold spaces; the brackets are not part of the address.
        assertEquals("https://example.com/a b", addressOf("<https://example.com/a b>"))
    }

    @Test
    fun entitiesAndEscapesAreDecodedExactlyOnce() {
        assertEquals("https://example.com/?a=1&b=2", addressOf("https://example.com/?a=1&amp;b=2"))
        assertEquals("https://example.com/?a=&amp;", addressOf("https://example.com/?a=&amp;amp;"))
        assertEquals("https://example.com/&&&", addressOf("https://example.com/&#38;&#x26;&#X26;"))
        assertEquals("https://example.com/(x)\\", addressOf("https://example.com/\\(x\\)\\\\"))
        // An escaped entity stays literal text, not a second decoding.
        assertEquals("https://example.com/&amp;", addressOf("https://example.com/\\&amp;"))
        // A name the HTML table does not hold is left as written; a forbidden code point is replaced.
        assertEquals("https://example.com/&bogus;", addressOf("https://example.com/&bogus;"))
        assertEquals("https://example.com/�", addressOf("https://example.com/&#0;"))
    }

    @Test
    fun percentEscapesAreLeftForTheReceivingApp() {
        assertEquals("https://example.com/a%20b%26c", addressOf("https://example.com/a%20b%26c"))
        // An entity that decodes to '%' does not then decode the escape it forms.
        assertEquals("https://example.com/%41", addressOf("https://example.com/&#37;41"))
    }

    @Test
    fun anAutolinkKeepsItsBackslashesAndDecodesItsEntities() {
        assertEquals("https://example.com/a\\_b&c", "https://example.com/a\\_b&amp;c".decodeMarkdown(processEscapes = false))
    }

    @Test
    fun aRelativeDestinationIsNotOfferedToTheBrowser() {
        for (relative in listOf("notes/todo.md", "../todo.md", "./a:b", "/etc/hosts", "#section", "?q=1", "", "1http://x")) {
            assertNull(relative, addressOf(relative))
        }
    }

    @Test
    fun anyUriSchemeIsAWebLink() {
        for (address in listOf(
            "https://example.com/",
            "HTTPS://EXAMPLE.COM/",
            "mailto:owner@example.com",
            "tel:+5561999999999",
            "ftp://example.com/file",
            "ssh://lab",
            "x-notes+v1.2:item",
        )) {
            assertEquals(address, addressOf(address))
        }
        // The scheme is read after decoding, as the destination the link actually has.
        assertEquals("https://example.com/", addressOf("https&#58;//example.com/"))
        assertEquals("https://example.com/", addressOf("https\\://example.com/"))
    }
}
