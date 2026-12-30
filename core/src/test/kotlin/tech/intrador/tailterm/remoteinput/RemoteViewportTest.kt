package tech.intrador.tailterm.remoteinput

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteViewportTest {
    private fun assertClose(expected: Float, actual: Float, tolerance: Float = 0.001f) =
        assertEquals(expected, actual, tolerance)

    @Test
    fun fitShowsTheWholeFrameCentredInPortraitAndLandscape() {
        val portrait = RemoteViewport.fit(frameWidth = 1000, frameHeight = 500, viewWidth = 400f, viewHeight = 800f)
        assertClose(0.4f, portrait.scale)
        assertClose(0f, portrait.offsetX)
        assertClose(300f, portrait.offsetY)
        assertClose(1f, (portrait.scale / portrait.fitScale))

        val landscape = RemoteViewport.fit(frameWidth = 1000, frameHeight = 500, viewWidth = 800f, viewHeight = 400f)
        assertClose(0.8f, landscape.scale)
        assertClose(0f, landscape.offsetX)
        assertClose(0f, landscape.offsetY)
        assertClose(1f, (landscape.scale / landscape.fitScale))

        val wide = RemoteViewport.fit(frameWidth = 400, frameHeight = 800, viewWidth = 800f, viewHeight = 400f)
        assertClose(0.5f, wide.scale)
        assertClose(300f, wide.offsetX)
        assertClose(0f, wide.offsetY)
    }

    @Test
    fun mapsScreenPointsToExactFramebufferPixels() {
        val viewport = RemoteViewport.fit(1000, 500, 400f, 800f)

        val centre = viewport.screenToFrame(200f, 400f)
        assertNotNull(centre)
        assertClose(500f, centre!!.x)
        assertClose(250f, centre.y)
        assertEquals(FramePixel(500, 250), viewport.screenToPixel(200f, 400f))
        assertEquals(FramePixel(0, 0), viewport.screenToPixel(0f, 300f))
        assertEquals(FramePixel(999, 499), viewport.screenToPixel(399.999f, 499.999f))
    }

    @Test
    fun ignoresTouchOutsideTheImage() {
        val viewport = RemoteViewport.fit(1000, 500, 400f, 800f)

        assertNull(viewport.screenToFrame(200f, 299.9f))
        assertNull(viewport.screenToFrame(-1f, 400f))
        assertNull(viewport.screenToFrame(400f, 400f))
        assertNull(viewport.screenToFrame(200f, 500f))
        assertNull(viewport.screenToPixel(Float.NaN, 400f))
    }

    @Test
    fun clampsPixelsForADragThatLeavesTheImage() {
        val viewport = RemoteViewport.fit(1000, 500, 400f, 800f)

        assertEquals(FramePixel(0, 0), viewport.screenToPixelClamped(-100f, 100f))
        assertEquals(FramePixel(999, 499), viewport.screenToPixelClamped(9000f, 9000f))
        assertEquals(FramePixel(500, 250), viewport.screenToPixelClamped(200f, 400f))
    }

    @Test
    fun pinchZoomsAroundTheFocusWithoutMovingThePointUnderIt() {
        val viewport = RemoteViewport.fit(1000, 500, 400f, 800f)
        val zoomed = viewport.zoomed(2f, 200f, 400f)

        assertClose(0.8f, zoomed.scale)
        assertClose(2f, (zoomed.scale / zoomed.fitScale))
        assertClose(-200f, zoomed.offsetX)
        assertClose(200f, zoomed.offsetY)
        assertEquals(FramePixel(500, 250), zoomed.screenToPixel(200f, 400f))
    }

    @Test
    fun zoomIsClampedBetweenFitAndMaximum() {
        val viewport = RemoteViewport.fit(1000, 500, 400f, 800f)

        val zoomedOut = viewport.zoomed(0.01f, 200f, 400f)
        assertClose(1f, (zoomedOut.scale / zoomedOut.fitScale))
        assertClose(0.4f, zoomedOut.scale)
        assertClose(0f, zoomedOut.offsetX)
        assertClose(300f, zoomedOut.offsetY)

        val zoomedIn = viewport.zoomed(100f, 200f, 400f)
        assertClose(RemoteViewport.MAX_ZOOM, (zoomedIn.scale / zoomedIn.fitScale))
        assertClose(0.4f * RemoteViewport.MAX_ZOOM, zoomedIn.scale)
        assertTrue(zoomedIn.offsetX <= 0f)
        assertTrue(zoomedIn.offsetY <= 0f)
    }

    @Test
    fun panMovesTheImageAndStopsAtItsEdges() {
        val viewport = RemoteViewport.fit(500, 1000, 400f, 800f).zoomed(2f, 200f, 400f)
        assertClose(-200f, viewport.offsetX)
        assertClose(-400f, viewport.offsetY)

        val moved = viewport.pannedBy(50f, 30f)
        assertClose(-150f, moved.offsetX)
        assertClose(-370f, moved.offsetY)

        val topLeft = moved.pannedBy(10_000f, 10_000f)
        assertClose(0f, topLeft.offsetX)
        assertClose(0f, topLeft.offsetY)

        val bottomRight = moved.pannedBy(-10_000f, -10_000f)
        assertClose(-400f, bottomRight.offsetX)
        assertClose(-800f, bottomRight.offsetY)
    }

    @Test
    fun aSmallerImageStaysCentredOnTheAxisItDoesNotFill() {
        val viewport = RemoteViewport.fit(1000, 500, 400f, 800f)

        val panned = viewport.pannedBy(120f, 200f)
        assertClose(0f, panned.offsetX)
        assertClose(300f, panned.offsetY)
    }

    @Test
    fun resizingKeepsUnzoomedViewFittedAndCentredForRotation() {
        val portrait = RemoteViewport.fit(1000, 500, 400f, 800f)
        val landscape = portrait.resized(800f, 400f)

        assertClose(0.8f, landscape.scale)
        assertClose(1f, (landscape.scale / landscape.fitScale))
        assertClose(0f, landscape.offsetX)
        assertClose(0f, landscape.offsetY)
        assertEquals(FramePixel(500, 250), landscape.screenToPixel(400f, 200f))
    }

    @Test
    fun resizingKeepsZoomAndTheCentrePointWhileTheKeyboardShrinksTheView() {
        val portrait = RemoteViewport.fit(1000, 500, 400f, 800f)
        val zoomed = portrait.zoomed(2f, 200f, 400f)
        val rotated = zoomed.resized(800f, 400f)

        assertClose(2f, (rotated.scale / rotated.fitScale))
        assertClose(1.6f, rotated.scale)
        assertClose(-400f, rotated.offsetX)
        assertClose(-200f, rotated.offsetY)
        assertEquals(FramePixel(500, 250), rotated.screenToPixel(400f, 200f))

        val keyboard = portrait.resized(400f, 400f)
        assertClose(0.4f, keyboard.scale)
        assertClose(1f, (keyboard.scale / keyboard.fitScale))
        assertClose(0f, keyboard.offsetX)
        assertClose(100f, keyboard.offsetY)
        assertEquals(FramePixel(500, 250), portrait.screenToPixel(200f, 400f))
        assertEquals(FramePixel(500, 250), keyboard.screenToPixel(200f, 200f))
    }
}
