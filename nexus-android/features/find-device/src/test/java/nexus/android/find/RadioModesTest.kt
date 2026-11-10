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
}
