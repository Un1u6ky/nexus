package nexus.android.find

import android.bluetooth.BluetoothAdapter
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanSettings
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RadioModesTest {
    @Test
    fun onScreenTheRadioRunsAtFullSpeedForEveryDevice() {
        assertEquals(ScanSettings.SCAN_MODE_LOW_LATENCY, RadioModes.scanMode(false))
        assertEquals(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY, RadioModes.advertiseMode(false))
        assertFalse(RadioModes.filtered(false))
    }

    @Test
    fun inTheBackgroundTheRadioSavesTheBatteryAndLooksOnlyForNexus() {
        assertEquals(ScanSettings.SCAN_MODE_LOW_POWER, RadioModes.scanMode(true))
        assertEquals(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER, RadioModes.advertiseMode(true))
        assertTrue("an unfiltered scan stops while the screen is off", RadioModes.filtered(true))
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
