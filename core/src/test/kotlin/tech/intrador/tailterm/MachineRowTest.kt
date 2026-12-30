package tech.intrador.tailterm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a Machine's row on the list shows besides its name. */
class MachineRowTest {
    @Test
    fun aReportedMachineIsOnlineOrOffline() {
        assertEquals(MachineStatus.ONLINE, Machine("pine", online = true).status)
        assertEquals(MachineStatus.OFFLINE, Machine("pine", online = false).status)
    }

    @Test
    fun aManualMachineIsNeverCalledOnline() {
        assertEquals(MachineStatus.UNKNOWN, Machine("homelab", manual = true).status)
    }

    @Test
    fun theRowShowsTheFirstTailnetAddress() {
        val machine = Machine("pine", tailnetAddresses = listOf("100.64.0.7", "fd7a:115c:a1e0::7"))

        assertEquals("100.64.0.7", machine.rowAddress)
    }

    @Test
    fun anAddressThatIsTheNameIsNotRepeatedInTheRow() {
        val machine = Machine("100.64.0.9", manual = true)

        assertNull(machine.rowAddress)
        assertEquals("100.64.0.9", machine.shownAddress)
    }

    @Test
    fun aBlankLoginUserIsTheDefaultOne() {
        assertTrue(MachineOptions(loginUserOverride = "  ").sameChoiceAs(MachineOptions()))
        assertTrue(MachineOptions(loginUserOverride = "root ").sameChoiceAs(MachineOptions(loginUserOverride = "root")))
    }

    @Test
    fun anotherLoginUserOrTmuxChoiceIsAChange() {
        assertFalse(MachineOptions(loginUserOverride = "root").sameChoiceAs(MachineOptions()))
        assertFalse(MachineOptions(autoTmux = true).sameChoiceAs(MachineOptions()))
    }
}
