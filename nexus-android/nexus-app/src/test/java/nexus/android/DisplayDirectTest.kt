package nexus.android

import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DisplayDirectTest {
    private fun computer(
        name: String = "Desk",
        platform: String = "macos",
        trust: Int = TRUST_TRUSTED,
        online: Boolean = true,
        bluetooth: Boolean = true,
        lan: Boolean = false,
        direct: Boolean = false,
    ) = NexusDevice(
        UUID.randomUUID(), name, platform, "", 0, "", emptyList(), trust, online, bluetooth, lan, direct,
    )

    @Test fun onlyTrustedNearbyComputersWithoutARoute() {
        val desk = computer(name = "Desk")
        val linux = computer(name = "Lab", platform = "linux")
        val excluded = listOf(
            computer(lan = true),
            computer(direct = true),
            computer(online = false),
            computer(trust = TRUST_BLOCKED),
            computer(platform = "android"),
            computer(platform = "ios"),
            computer(bluetooth = false),
        )
        val found = displayDirectCandidates(listOf(desk, linux) + excluded, only = null)
        assertEquals(listOf("Desk", "Lab"), found.map { it.name })
    }

    @Test fun onlyKeepsThePickedComputer() {
        val desk = computer(name = "Desk")
        val lab = computer(name = "Lab", platform = "linux")
        assertEquals(listOf(desk.id), displayDirectCandidates(listOf(desk, lab), only = desk.id).map { it.id })
        assertTrue(displayDirectCandidates(listOf(desk, lab), only = UUID.randomUUID()).isEmpty())
    }
}
