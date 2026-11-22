package nexus.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ForegroundPlanTest {
    private fun asks(
        camera: Boolean = false,
        microphone: Boolean = false,
        sound: Boolean = false,
        standby: Boolean = false,
        cameraAllowed: Boolean = true,
        microphoneAllowed: Boolean = true,
        cameraHeld: Boolean = false,
        microphoneHeld: Boolean = false,
    ) = ForegroundPlan.asks(camera, microphone, sound, standby, cameraAllowed, microphoneAllowed, cameraHeld, microphoneHeld)

    @Test
    fun onScreenTheServiceTakesTheCameraAndTheMicrophoneForLater() {
        assertEquals(ForegroundAsk(camera = true, microphone = true, sound = false), asks(standby = true).first())
    }

    @Test
    fun withoutThePermissionTheTypeIsNotAskedFor() {
        val first = asks(standby = true, cameraAllowed = false, microphoneAllowed = false).first()
        assertFalse(first.camera)
        assertFalse(first.microphone)
    }

    @Test
    fun heldTypesStayWhenTheServiceIsStartedAgainOffScreen() {
        val first = asks(cameraHeld = true, microphoneHeld = true).first()
        assertTrue(first.camera)
        assertTrue(first.microphone)
    }

    @Test
    fun aRefusalDropsWhatIsNotHeldThenTheSoundThenEverything() {
        val list = asks(camera = true, microphone = true, sound = true, microphoneHeld = true)
        assertEquals(
            listOf(
                ForegroundAsk(camera = true, microphone = true, sound = true),
                ForegroundAsk(camera = false, microphone = true, sound = true),
                ForegroundAsk(camera = false, microphone = true, sound = false),
                ForegroundAsk(camera = false, microphone = false, sound = false),
            ),
            list,
        )
    }

    @Test
    fun aServiceThatHasEveryTypeIsNotStartedAgain() {
        assertTrue(ForegroundPlan.covered(0b0011, 0b0111))
        assertFalse(ForegroundPlan.covered(0b1001, 0b0001))
    }
}
