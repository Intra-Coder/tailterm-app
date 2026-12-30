package tech.intrador.tailterm.remoteinput

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteImeInputTest {
    private data class KeyCall(val keysym: Int, val pressed: Boolean)

    private class RecordingSink : RemoteInputSink {
        val keys = mutableListOf<KeyCall>()
        val pointers = mutableListOf<Triple<Int, Int, Int>>()

        override fun pointer(x: Int, y: Int, buttons: Int) {
            pointers += Triple(x, y, buttons)
        }

        override fun key(keysym: Int, pressed: Boolean) {
            keys += KeyCall(keysym, pressed)
        }

        fun taps(): List<Int> = keys.chunked(2).map { pair ->
            assertEquals("key event was not a press/release pair: $pair", pair[0].pressed, true)
            assertEquals("key event was not a press/release pair: $pair", pair[1].pressed, false)
            assertEquals(pair[0].keysym, pair[1].keysym)
            pair[0].keysym
        }
    }

    private class Fixture(active: Boolean = true) {
        val sink = RecordingSink()
        var now = 1_000L
        val router = RemoteImeRouter(sink, active = { active }, nowMillis = { now })
    }

    @Test
    fun committedTextIsSentOnceAndComposingTextIsHeldUntilCommit() {
        val fixture = Fixture()

        fixture.router.setComposingText("se")
        fixture.router.setComposingText("seg")
        assertTrue(fixture.sink.keys.isEmpty())

        fixture.router.commitText("seg")
        assertEquals(listOf(0x73, 0x65, 0x67).flatMap { listOf(it, it) }, fixture.sink.keys.map { it.keysym })
        assertEquals(listOf(true, false, true, false, true, false), fixture.sink.keys.map { it.pressed })

        fixture.router.finishComposingText()
        assertEquals(6, fixture.sink.keys.size)
    }

    @Test
    fun finishingCompositionCommitsThePendingTextOnce() {
        val fixture = Fixture()

        fixture.router.setComposingText("é")
        fixture.router.finishComposingText()
        fixture.router.finishComposingText()

        assertEquals(listOf(0xE9, 0xE9), fixture.sink.keys.map { it.keysym })
    }

    @Test
    fun commitReplacesPendingCompositionWithoutDuplicatingIt() {
        val fixture = Fixture()

        fixture.router.setComposingText("a")
        fixture.router.deleteSurroundingText(1, 0)
        fixture.router.commitText("á")

        assertEquals(listOf(0xE1, 0xE1), fixture.sink.keys.map { it.keysym })
    }

    @Test
    fun deletingInsideACompositionDoesNotSendBackspaceUntilTheCompositionIsGone() {
        val fixture = Fixture()

        fixture.router.setComposingText("ab")
        fixture.router.deleteSurroundingText(1, 0)
        fixture.router.finishComposingText()
        assertEquals(listOf(0x61, 0x61), fixture.sink.keys.map { it.keysym })
        fixture.sink.keys.clear()

        fixture.router.deleteSurroundingText(1, 0)
        assertEquals(listOf(RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE), fixture.sink.keys.map { it.keysym })
    }

    @Test
    fun backspaceWithAnEmptyLocalBufferStillSendsBackspace() {
        val fixture = Fixture()

        fixture.router.deleteSurroundingText(1, 0)
        fixture.router.deleteSurroundingText(2, 0)

        assertEquals(
            listOf(
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
            ),
            fixture.sink.keys.map { it.keysym },
        )
    }

    @Test
    fun deletingAfterTheCursorSendsDeleteAndIgnoresNegativeLengths() {
        val fixture = Fixture()

        fixture.router.deleteSurroundingText(-1, 2)
        fixture.router.deleteSurroundingText(0, 1)

        assertEquals(
            listOf(
                RemoteKeysyms.DELETE, RemoteKeysyms.DELETE,
                RemoteKeysyms.DELETE, RemoteKeysyms.DELETE,
                RemoteKeysyms.DELETE, RemoteKeysyms.DELETE,
            ),
            fixture.sink.keys.map { it.keysym },
        )
    }

    @Test
    fun codePointDeletionHandlesSurrogatePairsInComposition() {
        val fixture = Fixture()

        fixture.router.setComposingText("😀a")
        fixture.router.deleteSurroundingTextInCodePoints(1, 0)
        fixture.router.finishComposingText()
        assertEquals(listOf(0x0101F600, 0x0101F600), fixture.sink.keys.map { it.keysym })
        fixture.sink.keys.clear()

        fixture.router.deleteSurroundingTextInCodePoints(1, 0)
        fixture.sink.keys.clear()
        fixture.router.setComposingText("😀a")
        fixture.router.deleteSurroundingTextInCodePoints(2, 0)
        fixture.router.finishComposingText()
        assertTrue(fixture.sink.keys.isEmpty())
    }

    @Test
    fun editorActionSendsOneEnterTap() {
        val fixture = Fixture()

        fixture.router.performEditorAction()

        assertEquals(listOf(RemoteKeysyms.RETURN, RemoteKeysyms.RETURN), fixture.sink.keys.map { it.keysym })
    }

    @Test
    fun keyEventsSendOneTapOnDownAndIgnoreUp() {
        val fixture = Fixture()

        fixture.router.keyEvent(RemoteImeKey.Enter, RemoteImeKeyAction.Down)
        fixture.router.keyEvent(RemoteImeKey.Enter, RemoteImeKeyAction.Up)
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Up)
        fixture.router.keyEvent(RemoteImeKey.Delete, RemoteImeKeyAction.Down)
        fixture.router.keyEvent(RemoteImeKey.Delete, RemoteImeKeyAction.Up)

        assertEquals(
            listOf(
                RemoteKeysyms.RETURN, RemoteKeysyms.RETURN,
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
                RemoteKeysyms.DELETE, RemoteKeysyms.DELETE,
            ),
            fixture.sink.keys.map { it.keysym },
        )
    }

    @Test
    fun enterFromEditorActionOrKeyEventCommitsPendingCompositionFirst() {
        val fixture = Fixture()

        fixture.router.setComposingText("ab")
        fixture.router.performEditorAction()

        assertEquals(
            listOf(
                0x61, 0x61, 0x62, 0x62,
                RemoteKeysyms.RETURN, RemoteKeysyms.RETURN,
            ),
            fixture.sink.keys.map { it.keysym },
        )

        fixture.sink.keys.clear()
        fixture.now += RemoteImeRouter.CROSS_SOURCE_DEDUP_MILLIS + 1
        fixture.router.setComposingText("c")
        fixture.router.keyEvent(RemoteImeKey.Enter, RemoteImeKeyAction.Down)
        assertEquals(
            listOf(0x63, 0x63, RemoteKeysyms.RETURN, RemoteKeysyms.RETURN),
            fixture.sink.keys.map { it.keysym },
        )
    }

    @Test
    fun keyEventBackspaceDeletesCompositionBeforeRemoteBackspace() {
        val fixture = Fixture()

        fixture.router.setComposingText("ab")
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)
        assertTrue(fixture.sink.keys.isEmpty())
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)

        assertEquals(
            listOf(RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE),
            fixture.sink.keys.map { it.keysym },
        )
    }

    @Test
    fun twoImePathsForTheSameEnterSendOnlyOneEnter() {
        val fixture = Fixture()

        fixture.router.performEditorAction()
        fixture.now += 10
        fixture.router.keyEvent(RemoteImeKey.Enter, RemoteImeKeyAction.Down)
        fixture.now += 5
        fixture.router.commitText("\n")

        assertEquals(listOf(RemoteKeysyms.RETURN, RemoteKeysyms.RETURN), fixture.sink.keys.map { it.keysym })

        fixture.now += RemoteImeRouter.CROSS_SOURCE_DEDUP_MILLIS + 1
        fixture.router.performEditorAction()
        assertEquals(4, fixture.sink.keys.size)
    }

    @Test
    fun twoImePathsForTheSameBackspaceSendOnlyOneBackspace() {
        val fixture = Fixture()

        fixture.router.deleteSurroundingText(1, 0)
        fixture.now += 5
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)

        assertEquals(listOf(RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE), fixture.sink.keys.map { it.keysym })

        fixture.now += 5
        fixture.router.deleteSurroundingText(1, 0)
        assertEquals(4, fixture.sink.keys.size)
    }

    @Test
    fun repeatedDeletesFromTheSameImePathAreNeverSuppressed() {
        val fixture = Fixture()

        repeat(4) { fixture.router.deleteSurroundingText(1, 0) }
        assertEquals(4 * 2, fixture.sink.keys.size)

        fixture.now += RemoteImeRouter.CROSS_SOURCE_DEDUP_MILLIS + 1
        repeat(3) { fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down) }

        assertEquals(7 * 2, fixture.sink.keys.size)
        assertTrue(fixture.sink.keys.all { it.keysym == RemoteKeysyms.BACKSPACE })
    }

    @Test
    fun committedTextWithCrLfSendsOneEnterPerLineBreak() {
        val fixture = Fixture()

        fixture.router.commitText("a\r\nb\rc\nd")

        assertEquals(
            listOf(
                0x61, RemoteKeysyms.RETURN,
                0x62, RemoteKeysyms.RETURN,
                0x63, RemoteKeysyms.RETURN,
                0x64,
            ),
            fixture.sink.taps(),
        )

        fixture.sink.keys.clear()
        fixture.router.commitText("\r\n")
        assertEquals(listOf(RemoteKeysyms.RETURN), fixture.sink.taps())
    }

    @Test
    fun finishingCompositionWithCrLfSendsOneEnterPerLineBreak() {
        val fixture = Fixture()

        fixture.router.setComposingText("x\r\ny")
        fixture.router.finishComposingText()

        assertEquals(listOf(0x78, RemoteKeysyms.RETURN, 0x79), fixture.sink.taps())
    }

    @Test
    fun partialCompositionSendsOnlyItsFinalCommittedTextOnce() {
        val fixture = Fixture()

        fixture.router.setComposingText("a")
        fixture.router.setComposingText("ab")
        fixture.router.deleteSurroundingText(1, 0)
        fixture.router.commitText("ac")
        fixture.router.finishComposingText()

        assertEquals(listOf(0x61, 0x63), fixture.sink.taps())
    }

    @Test
    fun setComposingRegionFinishesPendingCompositionOnceAndDoesNotResendItsText() {
        val fixture = Fixture()

        fixture.router.setComposingText("abc")
        fixture.router.setComposingRegion(0, 3)
        assertEquals(listOf(0x61, 0x62, 0x63), fixture.sink.taps())

        fixture.router.finishComposingText()
        assertEquals(listOf(0x61, 0x62, 0x63), fixture.sink.taps())
    }

    @Test
    fun replacingAMarkedSentRegionDeletesTheOldLettersBeforeTheNewText() {
        val fixture = Fixture()
        fixture.router.commitText("abc")
        fixture.sink.keys.clear()

        fixture.router.setComposingRegion(0, 3)
        fixture.router.setComposingText("xy")
        assertTrue(fixture.sink.keys.isEmpty())
        fixture.router.commitText("xyz")

        assertEquals(
            listOf(
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
                0x78, 0x79, 0x7A,
            ),
            fixture.sink.taps(),
        )
    }

    @Test
    fun replaceTextFinishesCompositionDeletesItsRangeAndCommitsText() {
        val fixture = Fixture()
        fixture.router.commitText("abc")
        fixture.sink.keys.clear()

        fixture.router.replaceText(0, 3, "xy")

        assertEquals(
            listOf(
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
                0x78, 0x79,
            ),
            fixture.sink.taps(),
        )
    }

    @Test
    fun replaceTextAfterPendingCompositionDoesNotDuplicateTheCommittedReplacement() {
        val fixture = Fixture()

        fixture.router.setComposingText("ab")
        fixture.router.replaceText(0, 2, "xy")

        assertEquals(
            listOf(
                0x61, 0x62,
                RemoteKeysyms.BACKSPACE, RemoteKeysyms.BACKSPACE,
                0x78, 0x79,
            ),
            fixture.sink.taps(),
        )
    }

    @Test
    fun keyEventBackspaceDeletesAWholeSurrogatePair() {
        val fixture = Fixture()

        fixture.router.setComposingText("😀")
        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)
        assertTrue(fixture.sink.keys.isEmpty())

        fixture.router.keyEvent(RemoteImeKey.Backspace, RemoteImeKeyAction.Down)
        assertEquals(listOf(RemoteKeysyms.BACKSPACE), fixture.sink.taps())
    }

    @Test
    fun surroundingDeleteDoesNotSplitASurrogatePair() {
        val fixture = Fixture()

        fixture.router.setComposingText("😀a")
        fixture.router.deleteSurroundingText(1, 0)
        fixture.router.deleteSurroundingText(1, 0)
        assertTrue(fixture.sink.keys.isEmpty())
        fixture.router.deleteSurroundingText(1, 0)

        assertEquals(listOf(RemoteKeysyms.BACKSPACE), fixture.sink.taps())
    }

    @Test
    fun surroundingDeleteWithHugeCountsIsBoundedPerCall() {
        val fixture = Fixture()

        fixture.router.deleteSurroundingText(Int.MAX_VALUE, 0)
        assertEquals(RemoteImeRouter.MAX_REMOTE_DELETES, fixture.sink.taps().size)
        assertTrue(fixture.sink.taps().all { it == RemoteKeysyms.BACKSPACE })

        fixture.sink.keys.clear()
        fixture.router.deleteSurroundingText(10, 100)
        val taps = fixture.sink.taps()
        assertEquals(RemoteImeRouter.MAX_REMOTE_DELETES, taps.size)
        assertEquals(10, taps.count { it == RemoteKeysyms.BACKSPACE })
        assertEquals(RemoteImeRouter.MAX_REMOTE_DELETES - 10, taps.count { it == RemoteKeysyms.DELETE })

        fixture.sink.keys.clear()
        fixture.router.deleteSurroundingText(0, Int.MAX_VALUE)
        assertEquals(RemoteImeRouter.MAX_REMOTE_DELETES, fixture.sink.taps().size)
        assertTrue(fixture.sink.taps().all { it == RemoteKeysyms.DELETE })

        fixture.sink.keys.clear()
        fixture.router.deleteSurroundingTextInCodePoints(Int.MAX_VALUE, 0)
        assertEquals(RemoteImeRouter.MAX_REMOTE_DELETES, fixture.sink.taps().size)
        assertTrue(fixture.sink.taps().all { it == RemoteKeysyms.BACKSPACE })

        fixture.sink.keys.clear()
        fixture.router.replaceText(0, Int.MAX_VALUE, "x")
        assertEquals(RemoteImeRouter.MAX_REMOTE_DELETES + 1, fixture.sink.taps().size)
    }

    @Test
    fun visibleEnterAndBackspaceUseTheSameCompositionSemanticsAsTheIme() {
        val fixture = Fixture()

        fixture.router.setComposingText("😀a")
        fixture.router.pressControlKey(RemoteSpecialKey.Backspace)
        assertTrue(fixture.sink.keys.isEmpty())

        fixture.router.pressControlKey(RemoteSpecialKey.Enter)
        assertEquals(listOf(0x0101F600, RemoteKeysyms.RETURN), fixture.sink.taps())

        fixture.sink.keys.clear()
        fixture.router.pressControlKey(RemoteSpecialKey.Backspace)
        assertEquals(listOf(RemoteKeysyms.BACKSPACE), fixture.sink.taps())
    }

    @Test
    fun inactiveRouterSendsNothing() {
        val fixture = Fixture(active = false)

        fixture.router.setComposingText("abc")
        fixture.router.commitText("abc")
        fixture.router.performEditorAction()
        fixture.router.deleteSurroundingText(1, 0)
        fixture.router.keyEvent(RemoteImeKey.Enter, RemoteImeKeyAction.Down)

        assertTrue(fixture.sink.keys.isEmpty())
    }
}
