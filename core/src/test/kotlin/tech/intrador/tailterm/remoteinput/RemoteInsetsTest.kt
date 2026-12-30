package tech.intrador.tailterm.remoteinput

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteInsetsTest {
    @Test
    fun noKeyboardNeedsNoPadding() {
        assertFalse(RemoteInsets.imeNeedsPadding(imeBottomPx = 0, rootHeightPx = 2000, windowHeightPx = 2000))
    }

    @Test
    fun edgeToEdgeWindowThatDidNotShrinkNeedsImePadding() {
        assertTrue(RemoteInsets.imeNeedsPadding(imeBottomPx = 750, rootHeightPx = 2000, windowHeightPx = 2000))
        assertTrue(RemoteInsets.imeNeedsPadding(imeBottomPx = 750, rootHeightPx = 1880, windowHeightPx = 2000))
    }

    @Test
    fun windowAlreadyResizedByAdjustResizeDoesNotNeedDoublePadding() {
        assertFalse(RemoteInsets.imeNeedsPadding(imeBottomPx = 750, rootHeightPx = 1250, windowHeightPx = 2000))
        assertFalse(RemoteInsets.imeNeedsPadding(imeBottomPx = 750, rootHeightPx = 1180, windowHeightPx = 2000))
    }

    @Test
    fun missingMeasurementsFailClosed() {
        assertFalse(RemoteInsets.imeNeedsPadding(imeBottomPx = 500, rootHeightPx = 0, windowHeightPx = 2000))
        assertFalse(RemoteInsets.imeNeedsPadding(imeBottomPx = 500, rootHeightPx = 2000, windowHeightPx = 0))
        assertFalse(RemoteInsets.imeNeedsPadding(imeBottomPx = -1, rootHeightPx = 2000, windowHeightPx = 2000))
    }
}
