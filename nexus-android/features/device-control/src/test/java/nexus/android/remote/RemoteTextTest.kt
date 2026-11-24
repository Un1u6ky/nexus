package nexus.android.remote

import nexus.android.core.ControlState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteTextTest {
    @Test
    fun volumeLine() {
        assertNull(RemoteText.volume(null))
        assertEquals("40 %", RemoteText.volume(ControlState(0.4, false, emptyList())))
        assertEquals("40 % · muted", RemoteText.volume(ControlState(0.4, true, emptyList())))
    }

    @Test
    fun actionsFollowTheState() {
        assertTrue(RemoteText.can(null, "lock"))
        assertFalse(RemoteText.can(ControlState(null, null, listOf("mute")), "lock"))
        assertTrue(RemoteText.can(ControlState(null, null, listOf("lock")), "lock"))
    }

    @Test
    fun shutDownWaitsForTheComputerToOfferIt() {
        assertFalse(RemoteText.canShutDown(null))
        assertFalse(RemoteText.canShutDown(ControlState(null, null, listOf("lock"))))
        assertTrue(RemoteText.canShutDown(ControlState(null, null, listOf("lock", "shutdown"))))
    }
}
