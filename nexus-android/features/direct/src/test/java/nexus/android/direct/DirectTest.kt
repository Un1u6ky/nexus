package nexus.android.direct

import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TRUST_UNKNOWN
import org.junit.Assert.*
import org.junit.Test

class DirectTest {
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
