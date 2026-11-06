package nexus.android.find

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
}
