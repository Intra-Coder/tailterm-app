package tech.intrador.tailterm.remoteinput

import kotlin.math.abs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteGestureMapperTest {
    private data class PointerCall(val x: Int, val y: Int, val buttons: Int)

    private class RecordingSink : RemoteInputSink {
        val pointers = mutableListOf<PointerCall>()
        val keys = mutableListOf<Pair<Int, Boolean>>()

        override fun pointer(x: Int, y: Int, buttons: Int) {
            pointers += PointerCall(x, y, buttons)
        }

        override fun key(keysym: Int, pressed: Boolean) {
            keys += keysym to pressed
        }
    }

    private class Fixture(
        frameWidth: Int = 1000,
        frameHeight: Int = 500,
        viewWidth: Float = 400f,
        viewHeight: Float = 800f,
    ) {
        val sink = RecordingSink()
        var isActive = true
        var viewport: RemoteViewport? = RemoteViewport.fit(frameWidth, frameHeight, viewWidth, viewHeight)
        val mapper = RemoteGestureMapper(
            sink = sink,
            viewport = { viewport },
            onViewportChange = { viewport = it },
            active = { isActive },
        )
    }

    @Test
    fun aTapInsideTheImageIsAClickAtTheMappedPixel() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerUp(1, 200f, 400f)

        assertEquals(
            listOf(PointerCall(500, 250, RemoteButtons.LEFT), PointerCall(500, 250, 0)),
            fixture.sink.pointers,
        )
    }

    @Test
    fun aTapOutsideTheImageIsIgnored() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 100f)
        fixture.mapper.pointerUp(1, 200f, 100f)

        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)
    }

    @Test
    fun movementWithinTouchSlopIsStillATap() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerMove(1, 204f, 403f)
        fixture.mapper.pointerUp(1, 204f, 403f)

        assertEquals(
            listOf(PointerCall(500, 250, RemoteButtons.LEFT), PointerCall(500, 250, 0)),
            fixture.sink.pointers,
        )
    }

    @Test
    fun oneFingerDragPressesMovesAndReleasesTheLeftButton() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerMove(1, 204f, 402f)
        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)

        fixture.mapper.pointerMove(1, 210f, 405f)
        fixture.mapper.pointerMove(1, 220f, 410f)
        fixture.mapper.pointerUp(1, 230f, 415f)

        assertEquals(
            listOf(
                PointerCall(500, 250, RemoteButtons.LEFT),
                PointerCall(525, 262, RemoteButtons.LEFT),
                PointerCall(550, 275, RemoteButtons.LEFT),
                PointerCall(575, 287, 0),
            ),
            fixture.sink.pointers,
        )
    }

    @Test
    fun aDragStartingOutsideTheImageIsIgnored() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 100f)
        fixture.mapper.pointerMove(1, 250f, 400f)
        fixture.mapper.pointerUp(1, 250f, 400f)

        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)
    }

    @Test
    fun aDragLeavingTheImageClampsToItsBorder() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerMove(1, 500f, 100f)
        fixture.mapper.pointerUp(1, 500f, 100f)

        assertEquals(
            listOf(
                PointerCall(500, 250, RemoteButtons.LEFT),
                PointerCall(999, 0, RemoteButtons.LEFT),
                PointerCall(999, 0, 0),
            ),
            fixture.sink.pointers,
        )
    }

    @Test
    fun cancellingADragReleasesTheHeldButton() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerMove(1, 210f, 405f)
        fixture.mapper.cancel()

        assertEquals(
            listOf(
                PointerCall(500, 250, RemoteButtons.LEFT),
                PointerCall(525, 262, RemoteButtons.LEFT),
                PointerCall(525, 262, 0),
            ),
            fixture.sink.pointers,
        )
    }

    @Test
    fun pinchZoomsAroundTheMidpointWithoutSendingRemoteButtons() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 100f, 400f)
        fixture.mapper.pointerDown(2, 300f, 400f)
        fixture.mapper.pointerMove(1, 50f, 400f)
        fixture.mapper.pointerMove(2, 350f, 400f)
        fixture.mapper.pointerUp(1, 50f, 400f)
        fixture.mapper.pointerUp(2, 350f, 400f)

        val viewport = fixture.viewport!!
        assertEquals(0.6f, viewport.scale, 0.001f)
        assertEquals(-100f, viewport.offsetX, 0.001f)
        assertEquals(250f, viewport.offsetY, 0.001f)
        assertEquals(1.5f, viewport.scale / viewport.fitScale, 0.001f)
        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)
    }

    @Test
    fun twoFingerDragPansTheImageLocallyWithoutSendingRemoteButtons() {
        val fixture = Fixture(frameWidth = 500, frameHeight = 1000)
        fixture.viewport = fixture.viewport!!.zoomed(2f, 200f, 400f)
        val start = fixture.viewport!!

        fixture.mapper.pointerDown(1, 100f, 300f)
        fixture.mapper.pointerDown(2, 300f, 500f)
        fixture.mapper.pointerMove(1, 150f, 320f)
        fixture.mapper.pointerMove(2, 350f, 520f)
        fixture.mapper.pointerUp(1, 150f, 320f)
        fixture.mapper.pointerUp(2, 350f, 520f)

        val moved = fixture.viewport!!
        assertEquals(start.scale, moved.scale, 0.001f)
        assertEquals(-150f, moved.offsetX, 0.001f)
        assertEquals(-380f, moved.offsetY, 0.001f)
        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)
    }

    @Test
    fun liftingOnePinchFingerDoesNotBecomeATap() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 100f, 400f)
        fixture.mapper.pointerDown(2, 300f, 400f)
        fixture.mapper.pointerUp(1, 100f, 400f)
        fixture.mapper.pointerMove(2, 320f, 420f)
        fixture.mapper.pointerUp(2, 320f, 420f)

        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)
        assertEquals(1f, fixture.viewport!!.scale / fixture.viewport!!.fitScale, 0.001f)

        fixture.mapper.pointerDown(3, 200f, 400f)
        fixture.mapper.pointerUp(3, 200f, 400f)
        assertEquals(2, fixture.sink.pointers.size)
    }

    @Test
    fun aSecondFingerReleasesADragBeforeStartingTheTransform() {
        val fixture = Fixture()

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerMove(1, 210f, 405f)
        fixture.mapper.pointerDown(2, 300f, 400f)
        fixture.mapper.pointerMove(2, 350f, 400f)
        fixture.mapper.pointerUp(1, 210f, 405f)
        fixture.mapper.pointerUp(2, 350f, 400f)

        assertEquals(
            listOf(
                PointerCall(500, 250, RemoteButtons.LEFT),
                PointerCall(525, 262, RemoteButtons.LEFT),
                PointerCall(525, 262, 0),
            ),
            fixture.sink.pointers,
        )
        assertTrue(fixture.viewport!!.scale / fixture.viewport!!.fitScale > 1f)
    }

    @Test
    fun scrollSendsWheelButtonStepsAtTheMappedPoint() {
        val fixture = Fixture()

        fixture.mapper.scroll(200f, 400f, 2)
        fixture.mapper.scroll(200f, 400f, -1)
        fixture.mapper.scroll(200f, 100f, 4)

        assertEquals(
            listOf(
                PointerCall(500, 250, RemoteButtons.WHEEL_DOWN),
                PointerCall(500, 250, 0),
                PointerCall(500, 250, RemoteButtons.WHEEL_DOWN),
                PointerCall(500, 250, 0),
                PointerCall(500, 250, RemoteButtons.WHEEL_UP),
                PointerCall(500, 250, 0),
            ),
            fixture.sink.pointers,
        )
    }

    @Test
    fun inactiveMapperSendsAndTransformsNothing() {
        val fixture = Fixture()
        fixture.isActive = false
        val start = fixture.viewport

        fixture.mapper.pointerDown(1, 200f, 400f)
        fixture.mapper.pointerMove(1, 220f, 410f)
        fixture.mapper.pointerUp(1, 220f, 410f)
        fixture.mapper.pointerDown(2, 100f, 400f)
        fixture.mapper.pointerDown(3, 300f, 400f)
        fixture.mapper.pointerMove(2, 50f, 400f)
        fixture.mapper.pointerMove(3, 350f, 400f)
        fixture.mapper.scroll(200f, 400f, 3)

        assertEquals(emptyList<PointerCall>(), fixture.sink.pointers)
        assertEquals(start, fixture.viewport)
    }

    @Test
    fun withTheKeyboardOpenTheWholeFrameFitsAboveItAndATapMapsToTheImage() {
        val fixture = Fixture(frameWidth = 1440, frameHeight = 900, viewWidth = 1080f, viewHeight = 2340f)
        fixture.viewport = fixture.viewport!!.resized(1080f, 1000f)
        val viewport = fixture.viewport!!
        assertEquals(0.75f, viewport.scale, 0.001f)
        assertEquals(0f, viewport.offsetX, 0.001f)
        assertEquals(162.5f, viewport.offsetY, 0.001f)
        assertTrue(viewport.offsetY >= 0f)
        assertTrue(viewport.offsetY + viewport.frameHeight * viewport.scale <= 1000f)

        fixture.mapper.pointerDown(1, 540f, 500f)
        fixture.mapper.pointerUp(1, 540f, 500f)

        assertEquals(
            listOf(PointerCall(720, 450, RemoteButtons.LEFT), PointerCall(720, 450, 0)),
            fixture.sink.pointers,
        )
    }

    @Test
    fun aTapWithZoomPanAndKeyboardOpenMapsToTheRightFramePixel() {
        val fixture = Fixture(frameWidth = 1440, frameHeight = 900, viewWidth = 1080f, viewHeight = 2340f)
        val viewport = fixture.viewport!!
            .resized(1080f, 1000f)
            .zoomed(2f, 540f, 500f)
            .pannedBy(120f, -80f)
        fixture.viewport = viewport
        val target = FramePixel(900, 600)
        val screenX = viewport.offsetX + (target.x + 0.5f) * viewport.scale
        val screenY = viewport.offsetY + (target.y + 0.5f) * viewport.scale
        assertTrue(screenX in 0f..1080f && screenY in 0f..1000f)

        fixture.mapper.pointerDown(1, screenX, screenY)
        fixture.mapper.pointerUp(1, screenX, screenY)

        assertEquals(
            listOf(
                PointerCall(target.x, target.y, RemoteButtons.LEFT),
                PointerCall(target.x, target.y, 0),
            ),
            fixture.sink.pointers,
        )
    }

    @Test
    fun mapsALongTapFarFromTheOrigin() {
        val fixture = Fixture(frameWidth = 1280, frameHeight = 720, viewWidth = 360f, viewHeight = 720f)

        fixture.mapper.pointerDown(7, 180f, 360f)
        fixture.mapper.pointerUp(7, 180f, 360f)

        assertEquals(2, fixture.sink.pointers.size)
        val click = fixture.sink.pointers[0]
        assertEquals(RemoteButtons.LEFT, click.buttons)
        assertEquals(0, fixture.sink.pointers[1].buttons)
        assertTrue(abs(click.x - 640) <= 1)
        assertTrue(abs(click.y - 360) <= 1)
    }
}
