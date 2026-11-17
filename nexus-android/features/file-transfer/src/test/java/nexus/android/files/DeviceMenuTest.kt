package nexus.android.files

import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_TRUSTED
import org.junit.Assert.assertEquals
import org.junit.Test

class DeviceMenuTest {
    @Test
    fun touchAndHoldOffersHistoryThenRemoveThenBlock() {
        assertEquals(listOf("History", "Remove", "Block"), DeviceMenu.items)
    }

    @Test
    fun sendLineSaysWhetherTheComputerIsOnTheNetwork() {
        assertEquals(listOf("macOS", "Online"), DeviceLines.send(device(online = true)))
        assertEquals(listOf("macOS", "Offline"), DeviceLines.send(device(online = false)))
    }

    @Test
    fun devicesLineListsHowItIsReached() {
        assertEquals(
            listOf("Windows", "LAN", "BLE", "Offline"),
            DeviceLines.devices(device(online = false, platform = "windows", lan = true, bluetooth = true)),
        )
    }

    private fun device(online: Boolean, platform: String = "macos", lan: Boolean = false, bluetooth: Boolean = false) = NexusDevice(
        id = UUID(0, 1),
        name = "Desk",
        platform = platform,
        host = if (online) "10.0.0.2" else "",
        port = if (online) 4242 else 0,
        fingerprint = "aa",
        capabilities = listOf("file-transfer"),
        trust = TRUST_TRUSTED,
        online = online,
        bluetooth = bluetooth,
        lan = lan,
    )
}
