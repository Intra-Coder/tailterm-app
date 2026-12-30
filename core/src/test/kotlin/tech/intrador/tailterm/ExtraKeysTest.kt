package tech.intrador.tailterm

import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.ExtraKey.Alt
import tech.intrador.tailterm.ExtraKey.Arrows
import tech.intrador.tailterm.ExtraKey.Ctrl
import tech.intrador.tailterm.ExtraKey.Dash
import tech.intrador.tailterm.ExtraKey.End
import tech.intrador.tailterm.ExtraKey.Escape
import tech.intrador.tailterm.ExtraKey.Home
import tech.intrador.tailterm.ExtraKey.PageDown
import tech.intrador.tailterm.ExtraKey.PageUp
import tech.intrador.tailterm.ExtraKey.Paste
import tech.intrador.tailterm.ExtraKey.Pipe
import tech.intrador.tailterm.ExtraKey.Slash
import tech.intrador.tailterm.ExtraKey.Tab
import tech.intrador.tailterm.ExtraKey.Tilde

class ExtraKeysTest {
    @Test
    fun theDefaultRowHasEveryKeyInItsGroups() {
        val layout = ExtraKeysLayout.Default
        assertEquals(listOf(Escape, Paste, Ctrl, Alt, Tab, Arrows, Pipe, Slash, Dash, Tilde, Home, End, PageUp, PageDown), layout.shown)
        assertEquals(
            listOf(listOf(Escape), listOf(Paste), listOf(Ctrl, Alt, Tab), listOf(Arrows), listOf(Pipe, Slash, Dash, Tilde), listOf(Home, End, PageUp, PageDown)),
            layout.rowGroups,
        )
    }

    @Test
    fun anOrderTheOwnerSavedStaysAsItWasWhenTheAppGainsKeys() {
        val saved = "+Escape,+Ctrl,-Alt,+Tab,+Arrows,+Pipe,+Tilde,+Slash,+Paste"
        val layout = ExtraKeysLayout.decode(saved)
        assertEquals(listOf(Escape, Ctrl, Tab, Arrows, Pipe, Tilde, Slash, Paste), layout.shown)
        // The keys the app gained wait at the end of the settings list, for the owner to show.
        assertEquals(listOf(Dash, Home, End, PageUp, PageDown), layout.keys.takeLast(5).map { it.key })
        assertEquals(layout.shown + Home, layout.toggled(Home).shown)
    }

    @Test
    fun aHiddenKeyLeavesTheRowAndComesBackInItsPlace() {
        val hidden = ExtraKeysLayout.Default.toggled(Tab)
        assertEquals(listOf(Escape, Paste, Ctrl, Alt, Arrows, Pipe, Slash, Dash, Tilde, Home, End, PageUp, PageDown), hidden.shown)
        assertFalse(hidden.isShown(Tab))
        assertEquals(ExtraKeysLayout.Default, hidden.toggled(Tab))
    }

    @Test
    fun theRowFollowsTheChosenOrderAndGroupsOnlyNeighbouringKindredKeys() {
        // Paste first, the arrows moved between Ctrl and Alt.
        val layout = ExtraKeysLayout.Default.moved(Paste, 0).moved(Arrows, 3)
        assertEquals(listOf(Paste, Escape, Ctrl, Arrows, Alt, Tab, Pipe, Slash, Dash, Tilde, Home, End, PageUp, PageDown), layout.shown)
        assertEquals(
            listOf(listOf(Paste), listOf(Escape, Ctrl), listOf(Arrows), listOf(Alt, Tab), listOf(Pipe, Slash, Dash, Tilde), listOf(Home, End, PageUp, PageDown)),
            layout.rowGroups,
        )
    }

    @Test
    fun hiddenKeysDoNotSplitAGroup() {
        val layout = ExtraKeysLayout.Default.moved(Tilde, 3).toggled(Tilde)
        assertEquals(listOf(Ctrl, Alt, Tab), layout.rowGroups[2])
    }

    @Test
    fun movingUpAndDownStopsAtTheEnds() {
        val layout = ExtraKeysLayout.Default
        val defaultOrder = listOf(Escape, Paste, Ctrl, Alt, Tab, Arrows, Pipe, Slash, Dash, Tilde, Home, End, PageUp, PageDown)
        for (stopped in listOf(layout.moved(Escape, -1), layout.moved(PageDown, layout.keys.size))) {
            assertEquals(defaultOrder, stopped.keys.map { it.key })
            assertEquals(defaultOrder, stopped.shown)
        }
        assertEquals(listOf(Paste, Escape), layout.moved(Escape, 1).keys.take(2).map { it.key })
    }

    @Test
    fun atLeastOneKeyStaysShown() {
        var layout = ExtraKeysLayout.Default
        for (key in ExtraKey.entries.drop(1)) layout = layout.toggled(key)
        assertEquals(listOf(Escape), layout.shown)
        assertFalse(layout.canHide(Escape))
        assertFalse(layout.canHide(Ctrl))
        val refused = layout.toggled(Escape)
        assertEquals(listOf(Escape), refused.shown)
        assertEquals(layout.keys.map { it.key }, refused.keys.map { it.key })
        assertTrue(refused.isShown(Escape))
        assertTrue(layout.toggled(Paste).canHide(Escape))
    }

    @Test
    fun restoringTheDefaultBringsBackEveryKeyAndOrder() {
        val changed = ExtraKeysLayout.Default.moved(Paste, 0).toggled(Arrows).toggled(Escape)
        assertEquals(ExtraKeysLayout.Default, changed.restored())
        assertFalse(changed.isDefault)
        assertTrue(changed.restored().isDefault)
    }

    @Test
    fun theStoredChoiceReadsBackAsTheSameLayout() = runBlocking {
        val store = InMemoryExtraKeysStore()
        assertEquals(ExtraKeysLayout.Default, store.layout.first())
        val chosen = ExtraKeysLayout.Default.moved(Slash, 0).toggled(Ctrl).toggled(Alt)
        store.save(chosen)
        assertEquals(chosen, store.layout.first())
        // What the phone writes and reads back across a restart.
        assertEquals(chosen, ExtraKeysLayout.decode(chosen.encode()))
    }

    @Test
    fun anUnreadableStoredChoiceFallsBackWithoutLosingTheKnownKeys() {
        assertEquals(ExtraKeysLayout.Default, ExtraKeysLayout.decode(null))
        assertEquals(ExtraKeysLayout.Default, ExtraKeysLayout.decode(""))
        assertEquals(ExtraKeysLayout.Default, ExtraKeysLayout.decode("garbage"))
        // Every key hidden would leave no row: the default replaces it.
        assertEquals(ExtraKeysLayout.Default, ExtraKeysLayout.decode(ExtraKey.entries.joinToString(",") { "-${it.name}" }))
        // Unknown and repeated entries are dropped; a key the stored list lacks joins at the end, hidden.
        val decoded = ExtraKeysLayout.decode("+Paste,+Bogus,-Escape,+Paste")
        assertEquals(listOf(Paste, Escape, Ctrl, Alt, Tab, Arrows, Pipe, Slash, Dash, Tilde, Home, End, PageUp, PageDown), decoded.keys.map { it.key })
        assertFalse(decoded.isShown(Escape))
        assertEquals(listOf(Paste), decoded.shown)
    }
}
