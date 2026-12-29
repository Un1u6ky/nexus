package nexus.android.find

import android.bluetooth.BluetoothAdapter
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanSettings
import java.util.UUID
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RadioModesTest {
    @Test fun linuxLinkOnlyAcceptsShortPresence() {
        val packet = byteArrayOf(2, 3) + ByteArray(16) { 1 } + byteArrayOf(1, 2, 0)
        val sighting = requireNotNull(BluetoothNearby.linuxPresence(packet))
        assertEquals("", sighting.name)
        assertEquals("", sighting.hosts)
        assertEquals(258, sighting.listenPort)
        assertEquals(null, BluetoothNearby.linuxPresence(packet + 1.toByte()))
        assertEquals(null, BluetoothNearby.linuxPresence(packet.copyOf().apply { this[1] = 5 }))
        assertEquals(null, BluetoothNearby.linuxPresence(packet.copyOf().apply { this[20] = 1 }))
    }

    @Test fun compactPresenceReducesReadsOnlyWhileItIsFresh() {
        assertTrue(RadioModes.infoDue(null, 25000, 26000))
        assertFalse(RadioModes.infoDue(1000, 25000, 26000))
        assertTrue(RadioModes.infoDue(1000, 25000, 40000))
        assertTrue(RadioModes.infoDue(1000, 60000, 61000))
        assertTrue(RadioModes.infoDue(1000, null, 21000))
    }

    @Test
    fun onScreenTheRadioRunsAtFullSpeed() {
        assertEquals(ScanSettings.SCAN_MODE_LOW_LATENCY, RadioModes.scanMode(false))
        assertEquals(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY, RadioModes.advertiseMode(false))
    }

    @Test
    fun inTheBackgroundTheRadioSavesTheBattery() {
        assertEquals(ScanSettings.SCAN_MODE_LOW_POWER, RadioModes.scanMode(true))
        assertEquals(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER, RadioModes.advertiseMode(true))
    }

    @Test
    fun theServiceInGuidOrderKeepsTheLastEightBytesAsWritten() {
        val service = UUID.fromString("E7584E58-5553-426C-4500-4E6578757301")
        val expected = intArrayOf(
            0x58, 0x4E, 0x58, 0xE7, 0x53, 0x55, 0x6C, 0x42,
            0x45, 0x00, 0x4E, 0x65, 0x78, 0x75, 0x73, 0x01,
        ).map { it.toByte() }.toByteArray()
        assertArrayEquals(expected, RadioModes.guidOrder(service))
    }

    @Test
    fun bluetoothSwitchedOffAndOnStartsTheRadioAgain() {
        assertEquals(AdapterStep.Forget, RadioModes.adapterStep(BluetoothAdapter.STATE_OFF, true))
        assertEquals(AdapterStep.Forget, RadioModes.adapterStep(BluetoothAdapter.STATE_OFF, false))
        assertEquals(AdapterStep.Start, RadioModes.adapterStep(BluetoothAdapter.STATE_ON, true))
        assertEquals("a paused radio stays paused", AdapterStep.Nothing, RadioModes.adapterStep(BluetoothAdapter.STATE_ON, false))
        assertEquals(AdapterStep.Nothing, RadioModes.adapterStep(BluetoothAdapter.STATE_TURNING_ON, true))
    }

    @Test
    fun aLongScanAndAnOldAdvertisementStartAgainBeforeAndroidQuietsThem() {
        assertTrue("never started", RadioModes.due(0, 5_000, RadioModes.SCAN_REFRESH_MS))
        assertFalse(RadioModes.due(1_000, 1_000 + RadioModes.SCAN_REFRESH_MS - 1, RadioModes.SCAN_REFRESH_MS))
        assertTrue(RadioModes.due(1_000, 1_000 + RadioModes.SCAN_REFRESH_MS, RadioModes.SCAN_REFRESH_MS))
        assertTrue("well before Android's 30 minutes", RadioModes.SCAN_REFRESH_MS < 30 * 60 * 1000L)
        assertTrue(RadioModes.due(1_000, 1_000 + RadioModes.ADVERT_REFRESH_MS, RadioModes.ADVERT_REFRESH_MS))
    }

    @Test
    fun aScanAndroidTurnedDownStartsAgainAfterHalfAMinute() {
        assertFalse("still young", RadioModes.scanSilent(1_000, 0, 1_000 + RadioModes.SCAN_QUIET_MS - 1))
        assertTrue(RadioModes.scanSilent(1_000, 0, 1_000 + RadioModes.SCAN_QUIET_MS))
        assertFalse("it heard something", RadioModes.scanSilent(1_000, 2_000, 1_000 + RadioModes.SCAN_QUIET_MS))
        assertFalse("not started", RadioModes.scanSilent(0, 0, 100_000))
        assertTrue("under Android's five starts in 30 seconds", RadioModes.SCAN_QUIET_MS > 30_000 / 5)
    }
}
