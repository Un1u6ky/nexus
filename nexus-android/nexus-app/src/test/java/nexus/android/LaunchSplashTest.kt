package nexus.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LaunchSplashTest {
    @Test
    fun playsOnceForALaunchByHand() {
        val splash = LaunchSplash()
        assertTrue(splash.take(firstCreate = true, sinceProcessStartMillis = 400, shareLaunch = false))
        // The window again, after a turn or a trip to the background: no animation.
        assertFalse(splash.take(firstCreate = true, sinceProcessStartMillis = 500, shareLaunch = false))
    }

    @Test
    fun skipsARunningNexusARebuiltWindowAndAShare() {
        assertFalse(LaunchSplash().take(firstCreate = true, sinceProcessStartMillis = 60_000, shareLaunch = false))
        assertFalse(LaunchSplash().take(firstCreate = false, sinceProcessStartMillis = 300, shareLaunch = false))
        assertFalse(LaunchSplash().take(firstCreate = true, sinceProcessStartMillis = 300, shareLaunch = true))
    }

    @Test
    fun stepsFollowTheConcept() {
        assertEquals(LaunchSplash.Step.Background, LaunchSplash.step(0.1f))
        assertEquals(LaunchSplash.Step.Logo, LaunchSplash.step(0.3f))
        assertEquals(LaunchSplash.Step.Pulse, LaunchSplash.step(0.6f))
        assertEquals(LaunchSplash.Step.Text, LaunchSplash.step(0.8f))
        assertEquals(LaunchSplash.Step.App, LaunchSplash.step(0.95f))
        assertEquals(0f, LaunchSplash.progress(0f, 0.2f, 0.5f), 0f)
        assertEquals(1f, LaunchSplash.progress(0.5f, 0.2f, 0.5f), 0f)
        assertTrue(LaunchSplash.progress(0.35f, 0.2f, 0.5f) > 0.5f)
    }
}
