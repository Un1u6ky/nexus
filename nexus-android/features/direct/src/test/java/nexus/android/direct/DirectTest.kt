package nexus.android.direct

import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TRUST_UNKNOWN
import org.junit.Assert.*
import org.junit.Test

class DirectTest {
    @Test fun retryOnlyTransientErrorsBeforeTheFirstWrite() {
        assertTrue(retryGatt(133, -1, 0))
        assertTrue(retryGatt(147, -1, 1))
        assertTrue(retryGatt(6, -1, 2))
        assertFalse(retryGatt(6, 0x13, 0))
        assertTrue(retryGatt(62, -1, 2))
        assertFalse(retryGatt(133, -1, 3))
        assertFalse(retryGatt(133, 0x14, 0))
        assertFalse(retryGatt(5, -1, 0))
    }

    @Test fun linuxHostOnlyAnswersAnOutstandingRequest() {
        assertNull(hostPlatform(0x15, false))
        assertEquals("linux", hostPlatform(0x15, true))
        assertEquals("android", hostPlatform(0x13, true))
        assertNull(hostPlatform(0x14, true))
        assertNull(hostPlatform(0x10, false))
        assertEquals("windows", hostPlatform(0x11, false))
    }

    @Test fun directRequiresTrustAndOnlyBluetooth() {
        val pc = NexusDevice(UUID.randomUUID(), "Desk", "windows", "", 0, "", emptyList(), TRUST_TRUSTED, true, true, false)
        assertTrue(eligible(pc))
        assertFalse(eligible(pc.copy(trust = TRUST_UNKNOWN)))
        assertFalse(eligible(pc.copy(lan = true)))
        assertFalse(eligible(pc.copy(direct = true)))
        assertFalse(eligible(pc.copy(bluetooth = false)))
        assertTrue(eligible(pc.copy(platform = "macos")))
        assertTrue(eligible(pc.copy(platform = "ios")))
        assertTrue(eligible(pc.copy(platform = "android")))
        assertTrue(eligible(pc.copy(platform = "linux")))
    }
}
