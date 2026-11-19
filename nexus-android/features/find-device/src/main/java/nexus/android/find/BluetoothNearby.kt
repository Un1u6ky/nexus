package nexus.android.find

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.SystemClock
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.UUID

data class NearbyAdvertisement(
    val id: UUID,
    val name: String,
    val platform: String,
    val hosts: String,
    val listenPort: Int,
)

class BluetoothNearby(private val context: Context) {
    var onNearby: ((NearbyAdvertisement) -> Unit)? = null
    var onFind: ((ByteArray) -> Unit)? = null
    var onStatus: ((String) -> Unit)? = null
    var onBlocked: ((String?) -> Unit)? = null
    /** The rotating id from the core, advertised instead of the device id. Without it a random id for this run. */
    var presence: (() -> UUID?)? = null
    /** Turns an advertised id back into a trusted device's id. */
    var resolve: ((UUID) -> UUID)? = null

    private val main = Handler(Looper.getMainLooper())
    private val manager = context.getSystemService(BluetoothManager::class.java)
    private val adapter = manager?.adapter
    private var server: BluetoothGattServer? = null
    private var scanning = false
    private var background = false
    private var advertisedId = UUID.randomUUID()
    private var deviceName = "Nexus"
    private var listenPort = 0
    private var fallback = false
    private var advertising = false
    private var advertisePending = false
    private var alternating = false
    private var advertiseOnly = true
    private var registered = false
    private var notedBlock: String? = null
    private val retry = Runnable { if (scanning) drive() }
    /** The core draws a new id every 15 minutes and on another network. Advertise it once it changes. */
    private val rotation = object : Runnable {
        override fun run() {
            val next = presence?.invoke()
            if (scanning && next != null && next != advertisedId) publish()
            main.postDelayed(this, ROTATE_CHECK_MS)
        }
    }
    private val duty = Runnable { flip() }
    private val adapterState = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
            val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
            when (RadioModes.adapterStep(state, scanning)) {
                AdapterStep.Start -> drive()
                AdapterStep.Forget -> {
                    forgetRadio()
                    blocked("Bluetooth is off")
                }
                AdapterStep.Nothing -> Unit
            }
        }
    }
    private val pending = HashMap<UUID, ByteArray>()
    private val partial = HashMap<String, ByteArray>()
    private val byRadio = HashMap<String, UUID>()
    private val byNexus = HashMap<UUID, BluetoothDevice>()
    private val gattOf = HashMap<String, BluetoothGatt>()
    private val reading = HashSet<UUID>()
    private val informedAt = HashMap<UUID, Long>()
    private val infoFailedAt = HashMap<UUID, Long>()

    fun start(name: String, port: Int) {
        presence?.invoke()?.let { advertisedId = it }
        main.removeCallbacks(rotation)
        main.postDelayed(rotation, ROTATE_CHECK_MS)
        deviceName = name
        listenPort = port
        scanning = true
        listenAdapter()
        drive()
    }

    fun pause() {
        scanning = false
        main.removeCallbacks(retry)
        main.removeCallbacks(duty)
        alternating = false
        stopRadio()
    }

    fun resume() {
        scanning = true
        drive()
    }

    /** In the background the radio saves the battery and scans only for Nexus devices. */
    fun setBackground(on: Boolean) {
        if (background == on) return
        background = on
        if (!scanning) return
        stopRadio()
        drive()
    }

    fun rename(name: String) {
        deviceName = name
        publish()
    }

    fun updateListenPort(port: Int) {
        if (port == 0) return
        listenPort = port
        publish()
    }

    fun ring(id: UUID, packet: ByteArray) {
        pending[id] = packet
        val device = byNexus[id] ?: return
        val existing = gattOf[device.address]
        if (existing != null) {
            val find = existing.getService(SERVICE)?.getCharacteristic(FIND)
            if (find != null) write(existing, find, packet)
            return
        }
        connect(device)
    }

    fun stop() {
        main.removeCallbacks(rotation)
        pause()
        if (registered) {
            runCatching { context.unregisterReceiver(adapterState) }
            registered = false
        }
        gattOf.values.forEach { runCatching { it.close() } }
        gattOf.clear()
        server?.close()
        server = null
    }

    private fun listenAdapter() {
        if (registered) return
        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(adapterState, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(adapterState, filter)
        }
        registered = true
    }

    private fun drive() {
        main.removeCallbacks(retry)
        if (!scanning) return
        if (adapter?.isEnabled != true) {
            blocked("Bluetooth is off")
            stopRadio()
            return
        }
        if (!radioPermissions()) {
            blocked("No Bluetooth permission")
            stopRadio()
            return
        }
        blocked(null)
        if (server == null) openServer()
        if (alternating) {
            if (advertiseOnly) advertise() else scan()
        } else {
            advertise()
            scan()
        }
    }

    private fun radioPermissions(): Boolean {
        if (Build.VERSION.SDK_INT < 31) return true
        return granted(android.Manifest.permission.BLUETOOTH_SCAN) &&
            granted(android.Manifest.permission.BLUETOOTH_CONNECT) &&
            granted(android.Manifest.permission.BLUETOOTH_ADVERTISE)
    }

    private fun granted(name: String): Boolean {
        return context.checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED
    }

    private fun blocked(message: String?) {
        val changed = notedBlock != message
        notedBlock = message
        main.post { onBlocked?.invoke(message) }
        if (changed && message != null) report(message)
    }

    private fun report(message: String) {
        main.post { onStatus?.invoke(message) }
    }

    private fun scheduleRetry() {
        if (!scanning) return
        if (alternating) {
            scheduleFlip()
            return
        }
        main.removeCallbacks(retry)
        main.postDelayed(retry, RETRY_MS)
    }

    private fun beginAlternate() {
        if (!scanning) return
        alternating = true
        advertiseOnly = true
        stopRadio()
        main.postDelayed({
            if (scanning && alternating && advertiseOnly) advertise()
        }, ADVERT_GAP_MS)
        scheduleFlip()
    }

    private fun scheduleFlip() {
        main.removeCallbacks(duty)
        main.postDelayed(duty, DUTY_MS)
    }

    private fun flip() {
        if (!scanning || !alternating) return
        advertiseOnly = !advertiseOnly
        stopRadio()
        main.postDelayed({
            if (!scanning || !alternating) return@postDelayed
            if (advertiseOnly) advertise() else scan()
        }, ADVERT_GAP_MS)
        scheduleFlip()
    }

    @SuppressLint("MissingPermission")
    private fun stopRadio() {
        runCatching { adapter?.bluetoothLeScanner?.stopScan(scanCallback) }
        advertising = false
        advertisePending = false
        runCatching { adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) }
    }

    /**
     * Bluetooth going off ends the advertisement, the GATT server, and every link without a callback.
     * What was kept from them is dropped, so the next start opens them again.
     */
    @SuppressLint("MissingPermission")
    private fun forgetRadio() {
        main.removeCallbacks(retry)
        main.removeCallbacks(duty)
        stopRadio()
        runCatching { server?.close() }
        server = null
        gattOf.values.forEach { runCatching { it.close() } }
        gattOf.clear()
        reading.clear()
        partial.clear()
    }

    @SuppressLint("MissingPermission")
    private fun scan() {
        if (!scanning) return
        if (!radioPermissions()) {
            blocked("No Bluetooth permission")
            return
        }
        val scanner = adapter?.bluetoothLeScanner
        if (scanner == null) {
            report("Bluetooth scan did not start")
            scheduleRetry()
            return
        }
        val settings = ScanSettings.Builder().setScanMode(RadioModes.scanMode(background)).build()
        val filters = if (RadioModes.filtered(background)) {
            listOf(android.bluetooth.le.ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build())
        } else {
            null
        }
        runCatching { scanner.stopScan(scanCallback) }
        try {
            scanner.startScan(filters, settings, scanCallback)
        } catch (error: SecurityException) {
            blocked("No Bluetooth permission")
        } catch (error: Exception) {
            report("Bluetooth scan failed: ${error.message ?: error.javaClass.simpleName}")
            scheduleRetry()
        }
    }

    private val scanCallback = object : ScanCallback() {
        @SuppressLint("MissingPermission")
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val record = result.scanRecord
            val payload = record?.getManufacturerSpecificData(0x4E58)
            val sighting = payload?.let { parse(it, result.device.name ?: record.deviceName) }?.let(::resolved)
            if (sighting != null) {
                remember(result.device, sighting.id)
                if (sighting.hosts.isEmpty()) {
                    if (infoDue(sighting.id)) {
                        reading.add(sighting.id)
                        connect(result.device)
                    }
                } else {
                    informedAt[sighting.id] = SystemClock.elapsedRealtime()
                    main.post { onNearby?.invoke(sighting) }
                }
                if (pending.containsKey(sighting.id)) connect(result.device)
                return
            }
            if (!advertises(record)) return
            if (byRadio.containsKey(result.device.address)) return
            connect(result.device)
        }

        override fun onScanFailed(errorCode: Int) {
            report("Bluetooth scan failed ($errorCode)")
            if (errorCode == ScanCallback.SCAN_FAILED_ALREADY_STARTED) return
            val hardware = errorCode == ScanCallback.SCAN_FAILED_OUT_OF_HARDWARE_RESOURCES ||
                errorCode == ScanCallback.SCAN_FAILED_INTERNAL_ERROR
            if (!alternating && hardware) {
                beginAlternate()
                return
            }
            if (alternating) {
                scheduleFlip()
                return
            }
            scheduleRetry()
        }
    }

    @SuppressLint("MissingPermission")
    private fun connect(device: BluetoothDevice) {
        if (gattOf.containsKey(device.address)) return
        val gatt = if (Build.VERSION.SDK_INT >= 23) {
            device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
        } else {
            device.connectGatt(context, false, gattCallback)
        }
        if (gatt != null) gattOf[device.address] = gatt
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                if (!gatt.requestMtu(185)) gatt.discoverServices()
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                val id = byRadio[gatt.device.address]
                if (id != null && reading.remove(id)) infoFailedAt[id] = SystemClock.elapsedRealtime()
                gatt.close()
                gattOf.remove(gatt.device.address)
            }
        }

        @SuppressLint("MissingPermission")
        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
            gatt.discoverServices()
        }

        @SuppressLint("MissingPermission")
        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val service = gatt.getService(SERVICE) ?: return
            val nexus = byRadio[gatt.device.address]
            val packet = nexus?.let { pending[it] }
            val find = service.getCharacteristic(FIND)
            if (packet != null && find != null) write(gatt, find, packet)
            service.getCharacteristic(INFO)?.let { gatt.readCharacteristic(it) }
        }

        override fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            deliverRead(gatt, characteristic)
        }

        override fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
            deliverRead(gatt, characteristic, value)
        }

        @SuppressLint("MissingPermission")
        override fun onCharacteristicWrite(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            if (characteristic.uuid != FIND) return
            val nexus = byRadio[gatt.device.address]
            if (status == BluetoothGatt.GATT_SUCCESS && nexus != null) pending.remove(nexus)
        }
    }

    @SuppressLint("MissingPermission")
    private fun deliverRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray? = null) {
        if (characteristic.uuid != INFO) return
        @Suppress("DEPRECATION")
        val bytes = value ?: characteristic.value ?: return
        val sighting = parse(bytes, gatt.device.name)?.let(::resolved) ?: return
        remember(gatt.device, sighting.id)
        reading.remove(sighting.id)
        infoFailedAt.remove(sighting.id)
        informedAt[sighting.id] = SystemClock.elapsedRealtime()
        main.post { onNearby?.invoke(sighting) }
        val packet = pending[sighting.id]
        val find = characteristic.service?.getCharacteristic(FIND)
        if (packet != null && find != null) {
            write(gatt, find, packet)
            return
        }
        if (packet == null) gatt.disconnect()
    }

    @SuppressLint("MissingPermission")
    private fun write(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, packet: ByteArray) {
        if (Build.VERSION.SDK_INT >= 33) {
            gatt.writeCharacteristic(characteristic, packet, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
        } else {
            @Suppress("DEPRECATION")
            characteristic.value = packet
            @Suppress("DEPRECATION")
            characteristic.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
            @Suppress("DEPRECATION")
            gatt.writeCharacteristic(characteristic)
        }
    }

    @SuppressLint("MissingPermission")
    private fun openServer() {
        if (server != null || !radioPermissions()) return
        try {
            server = manager?.openGattServer(context, serverCallback) ?: return
        } catch (error: SecurityException) {
            blocked("No Bluetooth permission")
            return
        }
        val service = BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(
            BluetoothGattCharacteristic(
                INFO,
                BluetoothGattCharacteristic.PROPERTY_READ,
                BluetoothGattCharacteristic.PERMISSION_READ,
            ),
        )
        val find = BluetoothGattCharacteristic(
            FIND,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_EXTENDED_PROPS,
            BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        val extended = BluetoothGattDescriptor(
            UUID.fromString("00002900-0000-1000-8000-00805f9b34fb"),
            BluetoothGattDescriptor.PERMISSION_READ,
        )
        @Suppress("DEPRECATION")
        extended.value = byteArrayOf(0x01, 0x00)
        find.addDescriptor(extended)
        service.addCharacteristic(find)
        server?.addService(service)
    }

    private val serverCallback = object : BluetoothGattServerCallback() {
        @SuppressLint("MissingPermission")
        override fun onServiceAdded(status: Int, service: BluetoothGattService) {
            if (status == BluetoothGatt.GATT_SUCCESS) publish()
        }

        @SuppressLint("MissingPermission")
        override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, characteristic: BluetoothGattCharacteristic) {
            if (characteristic.uuid != INFO) {
                server?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, offset, null)
                return
            }
            val payload = presence()
            val slice = if (offset >= payload.size) ByteArray(0) else payload.copyOfRange(offset, payload.size)
            server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, slice)
        }

        @SuppressLint("MissingPermission")
        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray?,
        ) {
            if (characteristic.uuid != FIND) {
                if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, offset, null)
                return
            }
            val incoming = value ?: ByteArray(0)
            val previous = if (offset == 0) ByteArray(0) else partial[device.address] ?: ByteArray(0)
            val merged = ByteArray(maxOf(previous.size, offset + incoming.size))
            previous.copyInto(merged)
            incoming.copyInto(merged, offset)
            partial[device.address] = merged
            if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, null)
            if (!preparedWrite && merged.size >= 155) {
                partial.remove(device.address)
                main.post { onFind?.invoke(merged.copyOf(155)) }
            }
        }

        @SuppressLint("MissingPermission")
        override fun onExecuteWrite(device: BluetoothDevice, requestId: Int, execute: Boolean) {
            val packet = partial.remove(device.address)
            server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
            if (execute && packet != null && packet.size >= 155) main.post { onFind?.invoke(packet.copyOf(155)) }
        }
    }

    @SuppressLint("MissingPermission")
    private fun publish() {
        presence?.invoke()?.let { advertisedId = it }
        if (alternating && !advertiseOnly) return
        if (advertising || advertisePending) {
            advertising = false
            advertisePending = false
            runCatching { adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseCallback) }
            main.postDelayed({ if (scanning) advertise() }, ADVERT_GAP_MS)
            return
        }
        advertise()
    }

    @SuppressLint("MissingPermission")
    private fun advertise() {
        if (!scanning) return
        if (advertising || advertisePending) return
        if (!radioPermissions()) {
            blocked("No Bluetooth permission")
            return
        }
        val advertiser = adapter?.bluetoothLeAdvertiser
        if (advertiser == null) {
            report("Bluetooth advertise did not start")
            scheduleRetry()
            return
        }
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(RadioModes.advertiseMode(background))
            .setConnectable(true)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .build()
        val data = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .addServiceUuid(ParcelUuid(SERVICE))
            .build()
        val response = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .addManufacturerData(0x4E58, advertPresence())
            .build()
        fallback = false
        advertisePending = true
        try {
            advertiser.startAdvertising(settings, data, response, advertiseCallback)
        } catch (error: SecurityException) {
            advertisePending = false
            blocked("No Bluetooth permission")
        } catch (error: Exception) {
            advertisePending = false
            report("Bluetooth advertise failed: ${error.message ?: error.javaClass.simpleName}")
            scheduleRetry()
        }
    }

    @SuppressLint("MissingPermission")
    private fun startCompact() {
        val advertiser = adapter?.bluetoothLeAdvertiser ?: return
        fallback = true
        runCatching { advertiser.stopAdvertising(advertiseCallback) }
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(RadioModes.advertiseMode(background))
            .setConnectable(true)
            .build()
        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(SERVICE))
            .setIncludeDeviceName(true)
            .build()
        try {
            advertiser.startAdvertising(settings, data, advertiseCallback)
        } catch (error: Exception) {
            report("Bluetooth advertise failed: ${error.message ?: error.javaClass.simpleName}")
            scheduleRetry()
        }
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings) {
            advertisePending = false
            advertising = true
        }

        override fun onStartFailure(errorCode: Int) {
            advertisePending = false
            if (errorCode == AdvertiseCallback.ADVERTISE_FAILED_ALREADY_STARTED) {
                advertising = true
                return
            }
            advertising = false
            report("Bluetooth advertise failed ($errorCode)")
            if (errorCode == AdvertiseCallback.ADVERTISE_FAILED_DATA_TOO_LARGE && !fallback) {
                startCompact()
                return
            }
            val hardware = errorCode == AdvertiseCallback.ADVERTISE_FAILED_TOO_MANY_ADVERTISERS ||
                errorCode == AdvertiseCallback.ADVERTISE_FAILED_INTERNAL_ERROR
            if (!alternating && hardware) {
                beginAlternate()
                return
            }
            if (alternating) {
                scheduleFlip()
                return
            }
            scheduleRetry()
        }
    }

    private fun advertPresence(): ByteArray {
        val full = presence()
        if (full.size <= 24) return full
        val out = ByteArray(21)
        out[0] = 2
        out[1] = 5
        nexus.android.core.uuidBytes(advertisedId).copyInto(out, 2)
        out[18] = (listenPort shr 8).toByte()
        out[19] = listenPort.toByte()
        return out
    }

    private fun infoDue(id: UUID): Boolean {
        val now = SystemClock.elapsedRealtime()
        val failed = infoFailedAt[id]
        if (failed != null && now - failed < 5_000) return false
        val known = informedAt[id]
        return known == null || now - known >= 20_000
    }

    private fun advertises(record: android.bluetooth.le.ScanRecord?): Boolean {
        if (record == null) return false
        if (record.serviceUuids?.any { it.uuid == SERVICE } == true) return true
        val raw = record.bytes ?: return false
        var index = 0
        while (index < raw.size) {
            val length = raw[index].toInt() and 0xff
            if (length == 0 || index + length >= raw.size) break
            val type = raw[index + 1].toInt() and 0xff
            if (type == 0x06 || type == 0x07) {
                var cursor = index + 2
                val end = index + 1 + length
                while (cursor + 16 <= end) {
                    if (matchesService(raw, cursor)) return true
                    cursor += 16
                }
            }
            index += length + 1
        }
        return false
    }

    private fun matchesService(raw: ByteArray, start: Int): Boolean {
        val msb = SERVICE.mostSignificantBits
        val lsb = SERVICE.leastSignificantBits
        val expected = byteArrayOf(
            (msb ushr 32).toByte(),
            (msb ushr 40).toByte(),
            (msb ushr 48).toByte(),
            (msb ushr 56).toByte(),
            (msb ushr 16).toByte(),
            (msb ushr 24).toByte(),
            msb.toByte(),
            (msb ushr 8).toByte(),
            (lsb ushr 56).toByte(),
            (lsb ushr 48).toByte(),
            (lsb ushr 40).toByte(),
            (lsb ushr 32).toByte(),
            (lsb ushr 24).toByte(),
            (lsb ushr 16).toByte(),
            (lsb ushr 8).toByte(),
            lsb.toByte(),
        )
        return expected.indices.all { raw[start + it] == expected[it] }
    }

    private fun resolved(sighting: NearbyAdvertisement): NearbyAdvertisement =
        resolve?.let { sighting.copy(id = it(sighting.id)) } ?: sighting

    private fun remember(device: BluetoothDevice, id: UUID) {
        byRadio[device.address] = id
        byNexus[id] = device
    }

    private fun presence(): ByteArray {
        val addresses = ipv4()
        val name = deviceName.toByteArray(Charsets.UTF_8)
        val id = nexus.android.core.uuidBytes(advertisedId)
        val out = ByteArray(2 + 16 + 2 + 1 + addresses.size * 4 + name.size)
        out[0] = 2
        out[1] = 5
        id.copyInto(out, 2)
        out[18] = (listenPort shr 8).toByte()
        out[19] = listenPort.toByte()
        out[20] = addresses.size.toByte()
        addresses.forEachIndexed { index, address -> address.copyInto(out, 21 + index * 4) }
        name.copyInto(out, 21 + addresses.size * 4)
        return out
    }

    companion object {
        private const val RETRY_MS = 2_000L
        private const val ROTATE_CHECK_MS = 30_000L
        private const val DUTY_MS = 4_000L
        private const val ADVERT_GAP_MS = 300L
        val SERVICE: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757301")
        val INFO: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757302")
        val FIND: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757303")

        fun parse(data: ByteArray, fallbackName: String?): NearbyAdvertisement? {
            var bytes = data
            if (bytes.size >= 2 && bytes[0] == 0x58.toByte() && bytes[1] == 0x4E.toByte()) {
                bytes = bytes.copyOfRange(2, bytes.size)
            }
            if (bytes.size >= 21 && bytes[0] == 2.toByte() && bytes[1].toInt() in 1..5) {
                val count = bytes[20].toInt() and 0xff
                val body = 21 + count * 4
                if (count <= 8 && bytes.size >= body) {
                    val hosts = (0 until count).joinToString(",") { index ->
                        val base = 21 + index * 4
                        "${bytes[base].toInt() and 0xff}.${bytes[base + 1].toInt() and 0xff}.${bytes[base + 2].toInt() and 0xff}.${bytes[base + 3].toInt() and 0xff}"
                    }
                    val name = bytes.copyOfRange(body, bytes.size).toString(Charsets.UTF_8).ifBlank { fallbackName ?: "Nexus" }
                    return NearbyAdvertisement(uuidAt(bytes, 2), name, platformName(bytes[1].toInt() and 0xff), hosts, ((bytes[18].toInt() and 0xff) shl 8) or (bytes[19].toInt() and 0xff))
                }
            }
            return null
        }

        private fun uuidAt(bytes: ByteArray, start: Int): UUID {
            var hi = 0L
            var lo = 0L
            for (index in 0 until 8) {
                hi = (hi shl 8) or (bytes[start + index].toLong() and 0xff)
                lo = (lo shl 8) or (bytes[start + 8 + index].toLong() and 0xff)
            }
            return UUID(hi, lo)
        }

        private fun platformName(code: Int) = when (code) {
            1 -> "macos"
            2 -> "windows"
            3 -> "linux"
            4 -> "ios"
            5 -> "android"
            else -> "macos"
        }

        private fun ipv4(): List<ByteArray> {
            val primary = ArrayList<ByteArray>()
            val extra = ArrayList<ByteArray>()
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
            for (iface in interfaces) {
                if (!iface.isUp || iface.isLoopback) continue
                val name = iface.name ?: continue
                for (address in iface.inetAddresses) {
                    if (address !is Inet4Address) continue
                    val bytes = address.address
                    if (!publish(name, bytes)) continue
                    if (name == "wlan0") primary.add(bytes) else extra.add(bytes)
                }
            }
            return (primary + extra).take(8)
        }

        private fun publish(name: String, bytes: ByteArray): Boolean {
            if (bytes.size != 4 || !routable(bytes) || junk(name)) return false
            if (mesh(name)) return true
            if (anonymous(name)) return false
            return ordinary(name) && privateLan(bytes)
        }

        private fun routable(bytes: ByteArray): Boolean {
            val a = bytes[0].toInt() and 0xff
            val b = bytes[1].toInt() and 0xff
            if (a == 0 || a == 127 || a >= 224) return false
            if (a == 169 && b == 254) return false
            return !(a == 198 && (b == 18 || b == 19))
        }

        private fun privateLan(bytes: ByteArray): Boolean {
            val a = bytes[0].toInt() and 0xff
            val b = bytes[1].toInt() and 0xff
            if (a == 10) return true
            if (a == 172 && b in 16..31) return true
            return a == 192 && b == 168
        }

        private fun junk(name: String): Boolean {
            val lower = name.lowercase()
            if (lower == "lo" || lower.startsWith("rmnet") || lower.startsWith("dummy")) return true
            return listOf("docker", "vmware", "vbox", "tunl").any { lower.contains(it) }
        }

        private fun mesh(name: String): Boolean {
            val lower = name.lowercase()
            return listOf("tailscale", "wireguard", "zerotier", "netbird").any { lower.contains(it) }
        }

        private fun anonymous(name: String): Boolean = name.lowercase().contains("tun") && !mesh(name)

        private fun ordinary(name: String): Boolean = !junk(name) && !anonymous(name) && !mesh(name)
    }
}
