package nexus.android.direct

import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.util.UUID
import nexus.android.core.NexusClient
import nexus.android.core.uuidBytes
import nexus.android.core.uuidOf

/** Manual pairing (0x17) or trusted-only presence refresh (0x18) as the BLE central. */
@TargetApi(29)
@SuppressLint("MissingPermission")
internal class DirectPairing(
    private val context: Context,
    private val core: NexusClient,
    private val target: BluetoothDevice,
    private val expected: UUID,
    private val refresh: Boolean,
    private val done: (Boolean, UUID?) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private val directService = UUID.fromString("E7584E58-5553-426C-4500-4E6578757305")
    private val nearbyService = UUID.fromString("E7584E58-5553-426C-4500-4E6578757301")
    private val exchange = UUID.fromString("E7584E58-5553-426C-4500-4E6578757306")
    private var gatt: BluetoothGatt? = null
    private var characteristic: BluetoothGattCharacteristic? = null
    private var stage = Stage.CONNECTING
    private var seen: UUID? = null
    private var attempt: ByteArray? = null
    private var localPeer: UUID? = null
    private var remoteDone = false
    private var payloadLimit = 19
    private var pendingInput = ByteArray(0)
    private var finished = false
    private val timeout = Runnable { fail() }

    private enum class Stage { CONNECTING, MTU, PRESENCE, PROBE_WRITE, PROBE_READ, PAIR_WRITE, PAIR_READ }

    fun start() {
        if (finished) return
        main.postDelayed(timeout, if (refresh) 35_000L else 150_000L)
        val link = target.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE)
        if (link == null) {
            fail()
            return
        }
        gatt = link
    }

    fun cancel() {
        if (finished) return
        finished = true
        main.removeCallbacks(timeout)
        attempt?.let { runCatching { core.cancelDirect(it) } }
        attempt = null
        gatt?.let { link ->
            gatt = null
            runCatching { link.disconnect() }
            runCatching { link.close() }
        }
    }

    private fun fail() {
        if (finished) return
        finished = true
        main.removeCallbacks(timeout)
        attempt?.let { runCatching { core.cancelDirect(it) } }
        attempt = null
        gatt?.let { link ->
            gatt = null
            runCatching { link.disconnect() }
            runCatching { link.close() }
        }
        done(false, null)
    }

    private fun finish(peer: UUID) {
        if (finished) return
        finished = true
        main.removeCallbacks(timeout)
        attempt = null
        gatt?.let { link ->
            gatt = null
            runCatching { link.disconnect() }
            runCatching { link.close() }
        }
        done(true, peer)
    }

    private fun event(link: BluetoothGatt, block: () -> Unit) {
        main.post {
            if (!finished && gatt === link) {
                runCatching(block).onFailure { fail() }
            }
        }
    }

    private fun read() {
        val link = gatt ?: error("no link")
        val ch = characteristic ?: error("no characteristic")
        if (!link.readCharacteristic(ch)) error("read")
    }

    private fun write(bytes: ByteArray) {
        val link = gatt ?: error("no link")
        val ch = characteristic ?: error("no characteristic")
        val ok = if (Build.VERSION.SDK_INT >= 33) {
            link.writeCharacteristic(ch, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothGatt.GATT_SUCCESS
        } else {
            @Suppress("DEPRECATION")
            ch.value = bytes
            @Suppress("DEPRECATION")
            ch.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
            @Suppress("DEPRECATION")
            link.writeCharacteristic(ch)
        }
        if (!ok) error("write")
    }

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(link: BluetoothGatt, status: Int, newState: Int) = event(link) {
            if (status != BluetoothGatt.GATT_SUCCESS || newState != BluetoothProfile.STATE_CONNECTED) {
                error("connect")
            }
            stage = Stage.MTU
            if (!link.requestMtu(185)) discover(link)
            else main.postDelayed({ event(link) { if (stage == Stage.MTU) discover(link) } }, 2500)
        }

        override fun onMtuChanged(link: BluetoothGatt, mtu: Int, status: Int) = event(link) {
            if (status == BluetoothGatt.GATT_SUCCESS) payloadLimit = (mtu - 4).coerceIn(19, 128)
            if (stage == Stage.MTU) discover(link)
        }

        private fun discover(link: BluetoothGatt) {
            stage = Stage.PRESENCE
            if (!link.discoverServices()) error("services")
        }

        override fun onServicesDiscovered(link: BluetoothGatt, status: Int) = event(link) {
            if (status != BluetoothGatt.GATT_SUCCESS) error("services")
            val ch = link.getService(directService)?.getCharacteristic(exchange)
                ?: link.getService(nearbyService)?.getCharacteristic(exchange)
                ?: error("no exchange characteristic")
            characteristic = ch
            read()
        }

        override fun onCharacteristicWrite(link: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) = event(link) {
            if (status != BluetoothGatt.GATT_SUCCESS || ch.uuid != exchange) error("write")
            when (stage) {
                Stage.PROBE_WRITE -> {
                    stage = Stage.PROBE_READ
                    read()
                }
                Stage.PAIR_WRITE -> {
                    stage = Stage.PAIR_READ
                    read()
                }
                else -> error("write stage")
            }
        }

        @Deprecated("Deprecated in Java")
        override fun onCharacteristicRead(link: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) {
            onCharacteristicRead(link, ch, @Suppress("DEPRECATION") ch.value ?: byteArrayOf(), status)
        }

        override fun onCharacteristicRead(link: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray, status: Int) = event(link) {
            if (status != BluetoothGatt.GATT_SUCCESS || ch.uuid != exchange) error("read")
            when (stage) {
                Stage.PRESENCE -> {
                    if (value.size != 16) error("presence")
                    val id = uuidOf(value)
                    if (core.resolvePresence(id) != expected && id != expected) error("another device")
                    seen = id
                    val local = core.presenceId() ?: error("presence")
                    if (local == id) error("own id")
                    stage = Stage.PROBE_WRITE
                    write(byteArrayOf(if (refresh) 0x18 else 0x17) + uuidBytes(local))
                }
                Stage.PROBE_READ -> {
                    if (!value.contentEquals(byteArrayOf(0x02))) error("declined")
                    val peerSeen = seen ?: error("presence")
                    attempt = core.beginDirectPair(peerSeen, true, refresh)
                    pendingInput = ByteArray(0)
                    pump()
                }
                Stage.PAIR_READ -> {
                    if (value.contentEquals(byteArrayOf(0x21))) {
                        remoteDone = true
                        pendingInput = ByteArray(0)
                    } else if (value.isNotEmpty() && value[0] == 0x20.toByte()) {
                        remoteDone = false
                        pendingInput = value.copyOfRange(1, value.size)
                    } else {
                        error("pair frame")
                    }
                    if (localPeer != null && pendingInput.isNotEmpty()) error("pair state")
                    pump()
                }
                else -> error("read stage")
            }
        }
    }

    private fun pump() {
        if (finished) return
        if (remoteDone && localPeer != null) {
            finish(localPeer!!)
            return
        }
        var output = ByteArray(0)
        if (localPeer == null) {
            val key = attempt ?: run {
                fail()
                return
            }
            val result = runCatching { core.pairDirect(key, pendingInput, payloadLimit) }.getOrNull() ?: run {
                fail()
                return
            }
            pendingInput = ByteArray(0)
            output = result.first
            localPeer = result.second
        }
        if (remoteDone && localPeer != null) {
            finish(localPeer!!)
            return
        }
        stage = Stage.PAIR_WRITE
        if (output.isEmpty() && pendingInput.isEmpty()) {
            // Keep polling while the other side waits for the person or finishes TLS without flooding GATT.
            main.postDelayed({ if (!finished && gatt != null && stage == Stage.PAIR_WRITE) runCatching { write(byteArrayOf(0x20)) }.onFailure { fail() } }, 100)
        } else {
            write(byteArrayOf(0x20) + output)
        }
    }
}
