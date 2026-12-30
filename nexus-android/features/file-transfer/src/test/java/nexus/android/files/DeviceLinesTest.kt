package nexus.android.files

import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TRUST_UNKNOWN
import org.junit.Assert.assertEquals
import org.junit.Test

class DeviceLinesTest {
    @Test
    fun sendLineSaysWhetherTheComputerIsOnTheNetwork() {
        assertEquals(listOf("macOS", "Online", "Trusted"), DeviceLines.send(device(online = true)))
        assertEquals(listOf("macOS", "Offline", "Trusted"), DeviceLines.send(device(online = false)))
    }

    @Test
    fun filesOffersConfirmedDevicesFirstThenUnconfirmedOnesOnTheNetwork() {
        val stranger = device(online = true).copy(id = UUID(0, 2), trust = TRUST_UNKNOWN)
        val blocked = device(online = true).copy(id = UUID(0, 3), trust = TRUST_BLOCKED)
        val away = device(online = false).copy(id = UUID(0, 4))
        val here = device(online = true)
        assertEquals(listOf(here.id, away.id, stranger.id), sendTargets(listOf(stranger, blocked, away, here)).map { it.id })
        assertEquals(listOf("macOS", "Online", "Not confirmed"), DeviceLines.send(stranger))
    }

    @Test
    fun devicesLineListsHowItIsReached() {
        assertEquals(
            listOf("Windows", "LAN", "BLE", "Offline"),
            DeviceLines.devices(device(online = false, platform = "windows", lan = true, bluetooth = true)),
        )
        assertEquals(
            listOf("Windows", "Nexus Direct", "BLE", "Online"),
            DeviceLines.devices(device(online = true, platform = "windows", lan = true, bluetooth = true, direct = true)),
        )
    }

    @Test fun ipadOsUsesCapabilityOrSavedSystem() {
        assertEquals("ipados", presentationPlatform("ios", listOf("phone-client")))
        assertEquals("ipados", presentationPlatform("ios", emptyList(), "iPadOS 27.2"))
        assertEquals("ios", presentationPlatform("ios", emptyList(), "iOS 27.2"))
        assertEquals("iPadOS", platformLabel("ipados"))
        assertEquals("android-tablet", presentationPlatform("android", listOf("phone-client")))
        assertEquals("android", presentationPlatform("android", emptyList()))
        assertEquals("Android", platformLabel("android-tablet"))
        assertEquals(
            listOf("iPadOS", "Online", "Trusted"),
            DeviceLines.send(device(online = true, platform = "ios", capabilities = listOf("file-transfer", "phone-client"))),
        )
        assertEquals(
            listOf("iPadOS", "Online", "Not confirmed"),
            DeviceLines.send(device(online = true, platform = "ios", capabilities = listOf("phone-client")).copy(trust = TRUST_UNKNOWN)),
        )
    }

    private fun device(
        online: Boolean,
        platform: String = "macos",
        lan: Boolean = false,
        bluetooth: Boolean = false,
        direct: Boolean = false,
        capabilities: List<String> = listOf("file-transfer"),
    ) = NexusDevice(
        id = UUID(0, 1),
        name = "Desk",
        platform = platform,
        host = if (online) "10.0.0.2" else "",
        port = if (online) 4242 else 0,
        fingerprint = "aa",
        capabilities = capabilities,
        trust = TRUST_TRUSTED,
        online = online,
        bluetooth = bluetooth,
        lan = lan,
        direct = direct,
    )
}
