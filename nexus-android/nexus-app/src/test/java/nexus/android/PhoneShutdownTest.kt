package nexus.android

import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class PhoneShutdownTest {
    @Before fun reset() { PhoneShutdown.inProcess = false }

    @After fun clear() { PhoneShutdown.inProcess = false }

    @Test fun powerOffAndTheOemVariantsCountAsShutdown() {
        assertTrue(PhoneShutdown.isShutdown("android.intent.action.ACTION_SHUTDOWN"))
        assertTrue(PhoneShutdown.isShutdown("android.intent.action.REBOOT"))
        assertTrue(PhoneShutdown.isShutdown("android.intent.action.QUICKBOOT_POWEROFF"))
        assertTrue(PhoneShutdown.isShutdown("com.htc.intent.action.QUICKBOOT_POWEROFF"))
        assertFalse(PhoneShutdown.isShutdown("android.intent.action.BOOT_COMPLETED"))
        assertFalse(PhoneShutdown.isShutdown(null))
    }

    @Test fun backgroundWorkComesBackAfterAKillButNotDuringShutdown() {
        assertTrue(PhoneShutdown.sticky(background = true, leaving = false))
        assertFalse(PhoneShutdown.sticky(background = true, leaving = true))
        assertFalse(PhoneShutdown.sticky(background = false, leaving = false))
    }

    @Test fun aShutdownASavedMarkOrTheSystemPropertyDropsTheService() {
        assertTrue(PhoneShutdown.leave("android.intent.action.ACTION_SHUTDOWN", marked = false, systemRequested = false))
        assertTrue(PhoneShutdown.leave(null, marked = true, systemRequested = false))
        assertTrue(PhoneShutdown.leave(null, marked = false, systemRequested = true))
        assertFalse(PhoneShutdown.leave(null, marked = false, systemRequested = false))
        PhoneShutdown.inProcess = true
        assertTrue(PhoneShutdown.leave(null, marked = false, systemRequested = false))
    }

    @Test fun aMarkFromTheLastPowerOffDoesNotStopTheNextBoot() {
        assertTrue(PhoneShutdown.markedThisBoot(markedAt = 2_000, bootedAt = 1_000))
        assertFalse(PhoneShutdown.markedThisBoot(markedAt = 500, bootedAt = 1_000))
        assertFalse(PhoneShutdown.markedThisBoot(markedAt = 0, bootedAt = 0))
    }
}
