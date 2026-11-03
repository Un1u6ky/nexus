package nexus.android.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraFrameTest {
    @Test
    fun fullHdIsSelected() {
        val (capW, capH) = CameraFrame.caps(1920, 1080)
        assertEquals(1920, capW)
        assertEquals(1080, capH)
        assertEquals(1920 to 1080, CameraFrame.choose(listOf(1920 to 1080, 1280 to 720), capW, capH))
        assertEquals(1080 to 1920, CameraFrame.outputSize(1920, 1080, 0))
        assertEquals(1080 to 1920, CameraFrame.outputSize(1920, 1080, 90))
        assertEquals(1080 to 1920, CameraFrame.outputSize(1920, 1080, 270))
        assertEquals(1920 to 1080, CameraFrame.outputSize(1920, 1080, 270, 90))
        assertEquals(1920 to 1080, CameraFrame.outputSize(1920, 1080, 270, 270))
        assertEquals(0, CameraFrame.heldAngle(0))
        assertEquals(0, CameraFrame.heldAngle(180))
        assertEquals(270, CameraFrame.heldAngle(90))
        assertEquals(90, CameraFrame.heldAngle(270))
        assertEquals(null, CameraFrame.heldAngle(-1))
        assertEquals(60, CameraFrame.reportedFps(listOf(15 to 60), 60))
    }

    @Test
    fun frameSizeComesFromTheSensor() {
        assertEquals(1280 to 720, CameraFrame.choose(listOf(1280 to 720, 640 to 480), 1920, 1080))
        assertEquals(640 to 480, CameraFrame.choose(listOf(4000 to 3000, 640 to 480), 1920, 1080))
        assertEquals(4000 to 3000, CameraFrame.choose(listOf(4000 to 3000), 1920, 1080))
        assertEquals(null, CameraFrame.choose(emptyList(), 1920, 1080))
    }

    @Test
    fun frontCameraStaysInsideTheSensor() {
        val width = 16
        val height = 8
        val angle = CameraFrame.displayAngle(270)
        val (outW, outH) = if (angle == 90 || angle == 270) height to width else width to height
        for (dy in 0 until outH) {
            for (dx in 0 until outW) {
                val (sx, sy) = CameraFrame.source(dx, dy, outW, width, height, 270, true)
                assertTrue(sx in 0 until width)
                assertTrue(sy in 0 until height)
                val (u, v) = CameraFrame.texture(dx / (outW - 1f), dy / (outH - 1f), 270, true)
                assertEquals(sx / (width - 1f), u, 0.001f)
                assertEquals(sy / (height - 1f), v, 0.001f)
            }
        }
    }

    @Test
    fun chromaUsesHalfTheLumaCoordinates() {
        val row = 16
        val pixel = 2
        val height = 8
        val limit = (height / 2) * row
        for (sy in 0 until height) {
            for (sx in 0 until 16) {
                assertTrue(CameraFrame.chromaIndex(sx, sy, row, pixel) < limit)
                if (sx >= 8) assertTrue("the right half used to walk off the chroma row", sx * pixel >= row)
            }
        }
    }
}
