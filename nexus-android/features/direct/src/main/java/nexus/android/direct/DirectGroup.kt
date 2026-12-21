package nexus.android.direct

import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pManager
import android.os.Handler
import android.os.Looper
import java.util.UUID
import nexus.android.core.NexusClient
import nexus.android.core.uuidBytes
import nexus.android.core.uuidOf

/** Android acts as the BLE central and group owner. Never remove a pre-existing group. */
@TargetApi(29)
@SuppressLint("MissingPermission")
@Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
internal class DirectGroup(
    private val context: Context,
    private val core: NexusClient,
    private val peer: UUID,
    private val requestedByClient: Boolean,
    private val wakeWindows: Boolean,
    private val busy: () -> Boolean,
    private val ready: (ByteArray, ByteArray) -> Unit,
    private val failed: () -> Unit,
    private val woke: () -> Unit,
) : BluetoothGattCallback() {
    private val main = Handler(Looper.getMainLooper())
    private val service = UUID.fromString("E7584E58-5553-426C-4500-4E6578757305")
    private val exchange = UUID.fromString("E7584E58-5553-426C-4500-4E6578757306")
    private val manager = context.getSystemService(WifiP2pManager::class.java)
    private var channel: WifiP2pManager.Channel? = null
    private var gatt: BluetoothGatt? = null
    private var characteristic: BluetoothGattCharacteristic? = null
    private var key: ByteArray? = null
    private var ssid: String? = null
    private var host: ByteArray? = null
    private var stopped = false
    private var creating = false
    private var created = false
    private var sent = -1

    fun start(device: BluetoothDevice) {
        gatt = device.connectGatt(context, false, this, BluetoothDevice.TRANSPORT_LE)
        if (gatt == null) failed()
    }

    private fun runStep(action: () -> Unit) {
        if (!stopped) runCatching(action).onFailure { failed() }
    }

    private fun event(link: BluetoothGatt, action: () -> Unit) {
        main.post { if (link === gatt) runStep(action) }
    }

    override fun onConnectionStateChange(link: BluetoothGatt, status: Int, state: Int) = event(link) {
        check(status == 0 && state == BluetoothProfile.STATE_CONNECTED && link.requestMtu(128))
    }

    override fun onMtuChanged(link: BluetoothGatt, mtu: Int, status: Int) = event(link) {
        check(status == 0 && mtu >= 24 && link.discoverServices())
    }

    override fun onServicesDiscovered(link: BluetoothGatt, status: Int) = event(link) {
        check(status == 0)
        characteristic = checkNotNull(link.getService(if (wakeWindows) UUID.fromString("E7584E58-5553-426C-4500-4E6578757301") else service)?.getCharacteristic(exchange))
        read()
    }

    private fun read() { check(gatt?.readCharacteristic(checkNotNull(characteristic)) == true) }

    private fun send(bytes: ByteArray) {
        val target = checkNotNull(characteristic)
        sent = bytes.first().toInt()
        target.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        target.value = bytes
        check(gatt?.writeCharacteristic(target) == true)
    }

    override fun onCharacteristicWrite(link: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) = event(link) {
        check(status == 0 && ch.uuid == exchange)
        if (wakeWindows) {
            gatt = null
            link.close()
            woke()
        } else if (sent == 5) {
            gatt = null
            link.close()
            ready(checkNotNull(key), checkNotNull(host))
        } else read()
    }

    override fun onCharacteristicRead(link: BluetoothGatt, ch: BluetoothGattCharacteristic, status: Int) {
        onCharacteristicRead(link, ch, ch.value ?: byteArrayOf(), status)
    }

    override fun onCharacteristicRead(link: BluetoothGatt, ch: BluetoothGattCharacteristic, value: ByteArray, status: Int) = event(link) {
        check(ch.uuid == exchange && status == 0)
        when (sent) {
            -1 -> {
                check(value.size == 16 && core.resolvePresence(uuidOf(value)) == peer)
                send(byteArrayOf(if (wakeWindows || requestedByClient) 0x14 else 0x13) + uuidBytes(checkNotNull(core.presenceId())))
            }
            0x13, 0x14 -> {
                check(value.contentEquals(byteArrayOf(1)))
                val (attempt, offer) = core.beginDirect(peer, true)
                key = attempt
                send(offer)
            }
            1 -> send(core.directStep(checkNotNull(key), value))
            3 -> if (value.contentEquals(byteArrayOf(0x12))) {
                main.postDelayed({ if (gatt === link) runStep(::read) }, 300)
            } else {
                val attempt = checkNotNull(key)
                val packet = core.directStep(attempt, value)
                val (name, password) = core.directCredentials(attempt)
                check(!busy() && core.devices().any { it.id == peer && eligible(it) })
                val radio = checkNotNull(manager)
                val session = checkNotNull(radio.initialize(context, Looper.getMainLooper()) { if (!stopped) failed() })
                channel = session
                val config = WifiP2pConfig.Builder().setNetworkName(name).setPassphrase(password).build()
                radio.createGroup(session, config, object : WifiP2pManager.ActionListener {
                    override fun onFailure(reason: Int) {
                        creating = false
                        if (stopped) session.close() else failed()
                    }
                    override fun onSuccess() {
                        creating = false
                        created = true
                        ssid = name
                        if (stopped) releaseGroup() else waitForAddress(packet)
                    }
                })
                creating = true
            }
            else -> failed()
        }
    }

    private fun waitForAddress(packet: ByteArray): Unit = runStep {
        checkNotNull(manager).requestConnectionInfo(channel) { info ->
            runStep {
                val address = info?.groupOwnerAddress?.address
                if (info?.isGroupOwner == true && address?.size == 4) {
                    host = address
                    send(packet + address)
                } else main.postDelayed({ waitForAddress(packet) }, 250)
            }
        }
    }

    private fun releaseGroup() {
        val session = channel ?: return
        if (creating) return
        channel = null
        if (!created) { session.close(); return }
        runCatching {
            checkNotNull(manager).requestGroupInfo(session) { group ->
                if (group?.networkName != ssid || !group.isGroupOwner) session.close()
                else runCatching {
                    checkNotNull(manager).removeGroup(session, object : WifiP2pManager.ActionListener {
                        override fun onSuccess() = session.close()
                        override fun onFailure(reason: Int) = session.close()
                    })
                }.onFailure { session.close() }
            }
        }.onFailure { session.close() }
    }

    fun stop() {
        stopped = true
        key?.let(core::cancelDirect)
        try { gatt?.close() } catch (_: SecurityException) { }
        gatt = null
        releaseGroup()
    }
}
