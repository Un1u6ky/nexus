package nexus.android.device

import nexus.android.core.ConnectionQuality
import nexus.android.core.NexusClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceModelTest {
    @Test
    fun storeCodeIsNotTheHeadline() {
        assertTrue(productCode("23030RAC7Y"))
        assertFalse(productCode("Redmi Note 12S"))
        assertEquals("Redmi Note 12S", modelHeadline("23030RAC7Y", "Redmi Note 12S"))
        assertEquals("Pixel 8", modelHeadline("Pixel 8", "Kitchen"))
    }

    @Test
    fun connectionSummaryShowsTheLinkAndLatency() {
        assertEquals("Not connected", connectionSummary(null))
        val lan = ConnectionQuality(
            route = NexusClient.DirectPlan.LAN,
            direct = false,
            lan = true,
            bluetooth = true,
            online = true,
            session = true,
            rttMs = 12,
            resumes = 0,
            resumeFailures = 0,
        )
        assertEquals("LAN · 12 ms", connectionSummary(lan))
        assertEquals("Nexus Direct · 12 ms", connectionSummary(lan.copy(direct = true)))
        val direct = lan.copy(route = NexusClient.DirectPlan.CONNECTED, direct = true, rttMs = -1, resumes = 1)
        assertEquals("Nexus Direct", connectionSummary(direct))
        assertEquals("Nexus Direct · 0 ms", connectionSummary(direct.copy(rttMs = 0)))
        assertEquals("Not connected", connectionSummary(direct.copy(direct = false, route = NexusClient.DirectPlan.HOST)))
    }
}
