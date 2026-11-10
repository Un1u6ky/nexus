package nexus.android.find

import android.bluetooth.BluetoothAdapter
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanSettings

/**
 * How hard the radio works. On screen it scans and advertises at full speed. In the background it saves the
 * battery, and it scans only for the Nexus service: Android stops an unfiltered scan while the screen is off.
 */
object RadioModes {
    fun scanMode(background: Boolean): Int =
        if (background) ScanSettings.SCAN_MODE_LOW_POWER else ScanSettings.SCAN_MODE_LOW_LATENCY

    fun advertiseMode(background: Boolean): Int =
        if (background) AdvertiseSettings.ADVERTISE_MODE_LOW_POWER else AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY

    fun filtered(background: Boolean): Boolean = background

    /**
     * What a change of the Bluetooth switch asks for. Off always drops the old advertisement and server:
     * Android ends them without a word, and one kept as "running" would never be started again.
     */
    fun adapterStep(state: Int, wanted: Boolean): AdapterStep = when (state) {
        BluetoothAdapter.STATE_OFF -> AdapterStep.Forget
        BluetoothAdapter.STATE_ON -> if (wanted) AdapterStep.Start else AdapterStep.Nothing
        else -> AdapterStep.Nothing
    }
}

enum class AdapterStep { Start, Forget, Nothing }
