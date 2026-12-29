package nexus.android.find

import android.bluetooth.BluetoothAdapter
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanSettings
import java.util.UUID

/**
 * How hard the radio works. On screen it scans and advertises at full speed. In the background it saves the
 * battery. Either way the scan hears only Nexus devices: an unfiltered scan woke the app for every Bluetooth
 * device around, about 50 times a second, and Android stops one while the screen is off.
 */
object RadioModes {
    // Short Linux advertisements refresh presence. Read Info less often for the name and mesh addresses.
    fun infoDue(full: Long?, compact: Long?, now: Long): Boolean {
        val interval = if (compact != null && now - compact < 15_000) 60_000L else 20_000L
        return full == null || now - full >= interval
    }

    fun scanMode(background: Boolean): Int =
        if (background) ScanSettings.SCAN_MODE_LOW_POWER else ScanSettings.SCAN_MODE_LOW_LATENCY

    fun advertiseMode(background: Boolean): Int =
        if (background) AdvertiseSettings.ADVERTISE_MODE_LOW_POWER else AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY

    /**
     * [uuid] in the byte order of a Windows GUID in memory, the first three fields little-endian and the rest as
     * written. An advertisement that carries the service this way is still a Nexus one.
     */
    fun guidOrder(uuid: UUID): ByteArray {
        val msb = uuid.mostSignificantBits
        val lsb = uuid.leastSignificantBits
        return byteArrayOf(
            (msb ushr 32).toByte(),
            (msb ushr 40).toByte(),
            (msb ushr 48).toByte(),
            (msb ushr 56).toByte(),
            (msb ushr 16).toByte(),
            (msb ushr 24).toByte(),
            msb.toByte(),
            (msb ushr 8).toByte(),
        ) + ByteArray(8) { (lsb ushr (56 - it * 8)).toByte() }
    }

    /**
     * Android turns a scan that ran 30 minutes into one that hears only what other apps scan for, and the
     * computers dropped out of the list. Started again well before that.
     */
    const val SCAN_REFRESH_MS = 10 * 60 * 1000L

    /**
     * An advertisement Android ended without a word is started again at least this often. Not more often: each
     * start draws a new address, and the computers link again to read who the phone is.
     */
    const val ADVERT_REFRESH_MS = 15 * 60 * 1000L

    /**
     * Android allows five scan starts in 30 seconds and turns down the next without a callback: the phone then
     * scanned nothing until Nexus started again. A scan that heard nothing for this long is started again.
     */
    const val SCAN_QUIET_MS = 35_000L

    /** Whether a scan started at [startedAt] that last heard something at [heardAt] looks dead by [now]. */
    fun scanSilent(startedAt: Long, heardAt: Long, now: Long): Boolean =
        startedAt != 0L && heardAt < startedAt && now - startedAt >= SCAN_QUIET_MS

    /** A link to a computer that never answers is closed after this long, or the next one to it never opens. */
    const val LINK_TIMEOUT_MS = 30_000L

    /** Whether something started at [startedAt] should start again by [now]. Never started counts as due. */
    fun due(startedAt: Long, now: Long, every: Long): Boolean = startedAt == 0L || now - startedAt >= every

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
