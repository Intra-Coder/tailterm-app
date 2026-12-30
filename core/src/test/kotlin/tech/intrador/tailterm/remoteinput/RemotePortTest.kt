package tech.intrador.tailterm.remoteinput

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RemotePortTest {
    @Test
    fun theDefaultPortIsStandardsVnc() {
        assertEquals(5900, RemotePort.DEFAULT)
    }

    @Test
    fun acceptsPortsInOneTo65535() {
        assertEquals(1, RemotePort.parse("1"))
        assertEquals(5900, RemotePort.parse("5900"))
        assertEquals(65535, RemotePort.parse("65535"))
        assertEquals(5901, RemotePort.parse(" 5901 "))
    }

    @Test
    fun rejectsOutOfRangeNonDecimalAndEmptyText() {
        assertNull(RemotePort.parse(""))
        assertNull(RemotePort.parse("   "))
        assertNull(RemotePort.parse("0"))
        assertNull(RemotePort.parse("-1"))
        assertNull(RemotePort.parse("+5900"))
        assertNull(RemotePort.parse("5900.0"))
        assertNull(RemotePort.parse("590000"))
        assertNull(RemotePort.parse("65536"))
        assertNull(RemotePort.parse("59 00"))
        assertNull(RemotePort.parse("abc"))
        assertNull(RemotePort.parse("５９００"))
    }

    @Test
    fun validatesIntegerPorts() {
        assertTrue(RemotePort.isValid(1))
        assertTrue(RemotePort.isValid(5900))
        assertTrue(RemotePort.isValid(65535))
        assertFalse(RemotePort.isValid(0))
        assertFalse(RemotePort.isValid(65536))
        assertFalse(RemotePort.isValid(-1))
    }
}
