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
import android.bluetooth.le.ScanFilter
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
    var directRead: ((String) -> ByteArray?)? = null
    var directWrite: ((String, ByteArray) -> Boolean)? = null
    var directDisconnected: ((String) -> Unit)? = null
    private val directService = UUID.fromString("E7584E58-5553-426C-4500-4E6578757305")
    private val directExchange = UUID.fromString("E7584E58-5553-426C-4500-4E6578757306")
    private val directParts = LinkedHashMap<String, ByteArray>()
    var onNearby: ((NearbyAdvertisement) -> Unit)? = null
    var onFind: ((ByteArray) -> Unit)? = null
    var onStatus: ((String) -> Unit)? = null
    var onBlocked: ((String?) -> Unit)? = null
    /** The rotating id from the core, advertised instead of the device id. Without it a random id for this run. */
    var presence: (() -> UUID?)? = null
    /** Turns an advertised id back into a trusted device's id. */
    var resolve: ((UUID) -> UUID)? = null

    var onNotificationLink: ((String, Boolean) -> Unit)? = null
    var onNotificationWrite: ((String, ByteArray) -> Unit)? = null
    var onNotificationSent: ((String, Boolean) -> Unit)? = null
    var onNotificationMtu: ((String, Int) -> Unit)? = null
    var onNotificationReset: (() -> Unit)? = null
    private val notificationDevices = java.util.concurrent.ConcurrentHashMap<String, BluetoothDevice>()
    private val notificationMtus = java.util.concurrent.ConcurrentHashMap<String, Int>()

    @SuppressLint("MissingPermission")
    fun sendNotification(address: String, bytes: ByteArray): Boolean {
        val device = notificationDevices[address] ?: return false
        val gatt = server ?: return false
        val characteristic = gatt.getService(SERVICE)?.getCharacteristic(NOTIFICATIONS) ?: return false
        return runCatching {
            if (Build.VERSION.SDK_INT >= 33) {
                gatt.notifyCharacteristicChanged(device, characteristic, true, bytes) == BluetoothGatt.GATT_SUCCESS
            } else {
                @Suppress("DEPRECATION")
                characteristic.value = bytes
                @Suppress("DEPRECATION")
                gatt.notifyCharacteristicChanged(device, characteristic, true)
            }
        }.getOrDefault(false)
    }

    @SuppressLint("MissingPermission")
    fun disconnectNotification(address: String) {
        notificationMtus.remove(address)
        val device = notificationDevices.remove(address) ?: return
        runCatching { server?.cancelConnection(device) }
    }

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
            else if (scanning) watch()
            main.postDelayed(this, ROTATE_CHECK_MS)
        }
    }
    private var scanStartedAt = 0L
    @Volatile private var heardAt = 0L
    private var advertStartedAt = 0L
    // Some controllers stop sending connectable advertisements once a central connects.
    // A changed state is a useful time to make a missing subscriber discover us again.
    fun refreshForQuietSubscriber() {
        if (scanning && serverReady && !advertisePending &&
            RadioModes.due(advertStartedAt, SystemClock.elapsedRealtime(), 10_000L)) publish()
    }
    /** The GATT server has its service. An advertisement started before it leads computers to an empty phone. */
    private var serverReady = false
    /** Asked to advertise anew while the last start was still on its way. */
    private var republish = false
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
    private val partial = FindWrites()
    private val byRadio = HashMap<String, UUID>()
    private val byNexus = HashMap<UUID, BluetoothDevice>()
    private val gattOf = HashMap<String, BluetoothGatt>()
    private val reading = HashSet<UUID>()
    /** Computers linked to this phone's GATT server right now, reading it or ringing it. */
    private val serverLinks = java.util.Collections.synchronizedSet(HashSet<String>())
    /** Our reads that are done while the computer still reads us over the same link. */
    private val doneReading = java.util.Collections.synchronizedSet(HashSet<String>())
    /** Addresses whose cached service table was already thrown away once on this link. */
    private val refreshed = HashSet<String>()
    private val informedAt = HashMap<UUID, Long>()
    private val compactAt = HashMap<UUID, Long>()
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

    /** In the background the radio saves the battery. */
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

    fun deviceForDirect(id: UUID): BluetoothDevice? = byNexus[id]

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
        serverReady = false
        notificationDevices.clear()
        notificationMtus.clear()
        onNotificationReset?.invoke()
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

    /**
     * Android ends a scan's results after 30 minutes and an advertisement when a computer links to it, both
     * without a callback, so the phone and the computers lost each other over Bluetooth until Nexus came back
     * on screen. Checked every half minute: what is quiet or old starts again.
     */
    private fun watch() {
        if (adapter?.isEnabled != true || !radioPermissions()) return
        val now = SystemClock.elapsedRealtime()
        val advertPhase = !alternating || advertiseOnly
        val scanPhase = !alternating || !advertiseOnly
        if (advertPhase && !advertisePending && (!advertising || RadioModes.due(advertStartedAt, now, RadioModes.ADVERT_REFRESH_MS))) {
            publish()
        }
        val stale = RadioModes.due(scanStartedAt, now, RadioModes.SCAN_REFRESH_MS) ||
            RadioModes.scanSilent(scanStartedAt, heardAt, now)
        if (scanPhase && !alternating && stale) scan()
    }

    @SuppressLint("MissingPermission")
    private fun stopRadio() {
        runCatching { adapter?.bluetoothLeScanner?.stopScan(scanCallback) }
        scanStartedAt = 0L
        // A start still on its way is stopped in onStartSuccess, or it would stay in the stack for good.
        if (advertisePending) republish = true else stopAdvertisement()
    }

    @SuppressLint("MissingPermission")
    private fun stopAdvertisement() {
        advertising = false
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
        // Bluetooth off ended every advertisement, a start on its way included: nothing is left to wait for.
        advertising = false
        advertisePending = false
        republish = false
        runCatching { server?.close() }
        server = null
        serverReady = false
        gattOf.values.forEach { runCatching { it.close() } }
        gattOf.clear()
        serverLinks.clear()
        notificationDevices.clear()
        notificationMtus.clear()
        onNotificationReset?.invoke()
        doneReading.clear()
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
        val filters = scanFilters()
        runCatching { scanner.stopScan(scanCallback) }
        try {
            scanner.startScan(filters, settings, scanCallback)
            scanStartedAt = SystemClock.elapsedRealtime()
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
            heardAt = SystemClock.elapsedRealtime()
            val record = result.scanRecord
            val payload = record?.getManufacturerSpecificData(COMPANY)
            val advertised = payload?.let { parse(it, result.device.name ?: record.deviceName) }
            val sighting = advertised?.let(::resolved)
            if (sighting != null) {
                remember(result.device, sighting.id)
                if (sighting.hosts.isEmpty()) {
                    // A resolved rotating ID is a fresh sighting even when Info is busy.
                    // The system Bluetooth name can be unrelated to the Nexus name.
                    if (sighting.platform == "linux" && advertised.id != sighting.id) {
                        val now = SystemClock.elapsedRealtime()
                        if (RadioModes.due(compactAt[sighting.id] ?: 0, now, 4000L)) {
                            compactAt[sighting.id] = now
                            main.post { onNearby?.invoke(sighting.copy(name = "")) }
                        }
                    }
                    if (infoDue(sighting.id) && !reading.contains(sighting.id)) {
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
            // A Mac and a Windows PC advertise only the service: who they are is read over a link. It is read
            // again every 20 seconds, or the sighting went stale and the computer dropped off Bluetooth for good.
            val known = byRadio[result.device.address]
            if (known != null) {
                if (!infoDue(known) || reading.contains(known)) return
                reading.add(known)
            }
            connect(result.device)
        }

        override fun onScanFailed(errorCode: Int) {
            report("Bluetooth scan failed ($errorCode)")
            if (errorCode == ScanCallback.SCAN_FAILED_ALREADY_STARTED) return
            // Too many starts in 30 seconds: another one now is turned down too. The half-minute check retries.
            if (errorCode == SCAN_FAILED_SCANNING_TOO_FREQUENTLY) return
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
        if (gatt == null) return
        gattOf[device.address] = gatt
        // A link that never answers would hold its place for good: no later read or ring to that computer opened.
        main.postDelayed({
            if (gattOf[device.address] !== gatt) return@postDelayed
            gattOf.remove(device.address)
            byRadio[device.address]?.let { id -> if (reading.remove(id)) infoFailedAt[id] = SystemClock.elapsedRealtime() }
            // A reverse GATT read can share its physical link with a long-lived iOS subscription.
            // Release our client without disconnecting the subscribed central.
            if (!notificationDevices.containsKey(device.address)) runCatching { gatt.disconnect() }
            runCatching { gatt.close() }
        }, RadioModes.LINK_TIMEOUT_MS)
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                if (!gatt.requestMtu(185)) gatt.discoverServices()
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                val id = byRadio[gatt.device.address]
                if (id != null && reading.remove(id)) infoFailedAt[id] = SystemClock.elapsedRealtime()
                refreshed.remove(gatt.device.address)
                doneReading.remove(gatt.device.address)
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
            val service = gatt.getService(SERVICE)
            if (service == null) {
                // Android keeps the computer's old service table. A Mac builds its service anew with each
                // advertisement, so the table read from the cache had no Nexus service. Read it fresh once.
                if (refreshed.add(gatt.device.address) && clearCache(gatt) && gatt.discoverServices()) return
                release(gatt)
                return
            }
            refreshed.remove(gatt.device.address)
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
            // The ring is delivered: let go of the link so the computer advertises again and the next ring opens.
            if (nexus == null || !pending.containsKey(nexus)) release(gatt)
        }
    }

    @SuppressLint("MissingPermission")
    private fun deliverRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray? = null) {
        if (characteristic.uuid != INFO) return
        @Suppress("DEPRECATION")
        val bytes = value ?: characteristic.value ?: return
        val sighting = parse(bytes, gatt.device.name)?.let(::resolved)
        if (sighting == null) {
            release(gatt)
            return
        }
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
        if (packet == null) release(gatt)
    }

    /**
     * Ends our read of a computer. A Mac reads this phone over the same link at the same moment, and our
     * disconnect took the link down under it: the Mac never finished reading the phone and lost it over
     * Bluetooth. While the computer is still linked to our server, the link is left to the computer to end.
     */
    @SuppressLint("MissingPermission")
    private fun release(gatt: BluetoothGatt) {
        val address = gatt.device.address
        if (!serverLinks.contains(address) && !notificationDevices.containsKey(address)) {
            gatt.disconnect()
            return
        }
        doneReading.add(address)
        // macOS leaves a link the phone still holds open, so both sides waited out the 30-second limit and the
        // Mac's next ring queued behind it. The computer gets a few seconds to finish, no more.
        main.postDelayed({
            if (gattOf[address] !== gatt || notificationDevices.containsKey(address)) return@postDelayed
            if (doneReading.remove(address)) runCatching { gatt.disconnect() }
        }, RELEASE_WAIT_MS)
    }

    /** BluetoothGatt.refresh is hidden; without it Android answers from a stale cache of the computer's services. */
    private fun clearCache(gatt: BluetoothGatt): Boolean =
        runCatching { gatt.javaClass.getMethod("refresh").invoke(gatt) as? Boolean ?: false }.getOrDefault(false)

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
        val notifications = BluetoothGattCharacteristic(
            NOTIFICATIONS,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_INDICATE,
            BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        notifications.addDescriptor(BluetoothGattDescriptor(CCCD, BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE))
        service.addCharacteristic(notifications)
        // Return presence over the same GATT connection Linux opened to read our Info.
        service.addCharacteristic(BluetoothGattCharacteristic(
            LINK, BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE,
        ))
        server?.addService(service)
    }

    private val serverCallback = object : BluetoothGattServerCallback() {
        @SuppressLint("MissingPermission")
        override fun onServiceAdded(status: Int, service: BluetoothGattService) {
            if (status == BluetoothGatt.GATT_SUCCESS || service.uuid == directService) {
                if (service.uuid == SERVICE && directRead != null) {
                    val direct = BluetoothGattService(directService, BluetoothGattService.SERVICE_TYPE_PRIMARY)
                    direct.addCharacteristic(BluetoothGattCharacteristic(
                        directExchange, BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_WRITE,
                        BluetoothGattCharacteristic.PERMISSION_READ or BluetoothGattCharacteristic.PERMISSION_WRITE,
                    ))
                    if (server?.addService(direct) == true) return
                }
                serverReady = true
                main.post { if (scanning) publish() }
            }
        }

        @SuppressLint("MissingPermission")
        override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, characteristic: BluetoothGattCharacteristic) {
            if (characteristic.uuid == directExchange) {
                val data = directRead?.invoke(device.address)
                val valid = data != null && offset in 0..data.size
                server?.sendResponse(device, requestId, if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE,
                    offset, if (valid && data != null) data.copyOfRange(offset, data.size) else null)
                return
            }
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
            if (characteristic.uuid == directExchange) {
                val address = device.address
                val valid = if (value == null || value.isEmpty() || value.size > 129) false
                else if (!preparedWrite) offset == 0 && directWrite?.invoke(address, value) == true
                else synchronized(directParts) {
                    val previous = directParts.remove(address) ?: byteArrayOf()
                    if (offset != previous.size || offset + value.size > 129 || directParts.size >= 8) false
                    else { directParts[address] = previous + value; true }
                }
                if (responseNeeded) server?.sendResponse(device, requestId,
                    if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE, offset, if (preparedWrite && valid) value else null)
                return
            }
            if (characteristic.uuid == LINK) {
                val sighting = if (preparedWrite || offset != 0 || value == null) null else linuxPresence(value)
                if (responseNeeded) server?.sendResponse(device, requestId,
                    if (sighting != null) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE, offset, null)
                if (sighting != null) main.post {
                    if (!scanning) return@post
                    val known = resolved(sighting)
                    if (known.id == sighting.id) return@post
                    remember(device, known.id)
                    compactAt[known.id] = SystemClock.elapsedRealtime()
                    onNearby?.invoke(known)
                }
                return
            }
            if (characteristic.uuid == NOTIFICATIONS) {
                val valid = !preparedWrite && offset == 0 && value?.size == 17 && notificationDevices.containsKey(device.address)
                if (responseNeeded) server?.sendResponse(device, requestId, if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE, offset, null)
                if (valid && value != null) main.post { onNotificationWrite?.invoke(device.address, value) }
                return
            }
            if (characteristic.uuid != FIND) {
                if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, offset, null)
                return
            }
            when (val outcome = partial.write(device.address, offset, value ?: ByteArray(0), preparedWrite)) {
                FindWrites.Outcome.Refused -> {
                    if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_OFFSET, offset, null)
                }
                FindWrites.Outcome.Waiting -> {
                    if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, null)
                }
                is FindWrites.Outcome.Packet -> {
                    if (responseNeeded) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, null)
                    main.post { onFind?.invoke(outcome.bytes) }
                }
            }
        }

        @SuppressLint("MissingPermission")
        override fun onExecuteWrite(device: BluetoothDevice, requestId: Int, execute: Boolean) {
            val direct = synchronized(directParts) { directParts.remove(device.address) }
            if (direct != null) {
                partial.forget(device.address)
                val valid = !execute || directWrite?.invoke(device.address, direct) == true
                server?.sendResponse(device, requestId, if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE, 0, null)
                return
            }
            val packet = partial.execute(device.address, execute)
            server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
            if (packet != null) main.post { onFind?.invoke(packet) }
        }

        @SuppressLint("MissingPermission")
        override fun onDescriptorReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, descriptor: BluetoothGattDescriptor) {
            val valid = descriptor.uuid == CCCD && descriptor.characteristic.uuid == NOTIFICATIONS && offset == 0
            val value = if (notificationDevices.containsKey(device.address)) BluetoothGattDescriptor.ENABLE_INDICATION_VALUE else BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
            server?.sendResponse(device, requestId, if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE, offset, if (valid) value else null)
        }

        @SuppressLint("MissingPermission")
        override fun onDescriptorWriteRequest(device: BluetoothDevice, requestId: Int, descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?) {
            val on = value?.contentEquals(BluetoothGattDescriptor.ENABLE_INDICATION_VALUE) == true
            val off = value?.contentEquals(BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE) == true
            val valid = descriptor.uuid == CCCD && descriptor.characteristic.uuid == NOTIFICATIONS && !preparedWrite && offset == 0 && (on || off)
            if (valid) {
                if (on) notificationDevices[device.address] = device else notificationDevices.remove(device.address)
                main.post {
                    onNotificationLink?.invoke(device.address, on)
                    if (on) notificationMtus[device.address]?.let { onNotificationMtu?.invoke(device.address, it) }
                }
            }
            if (responseNeeded) server?.sendResponse(device, requestId, if (valid) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE, offset, null)
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) {
            main.post { onNotificationSent?.invoke(device.address, status == BluetoothGatt.GATT_SUCCESS) }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) {
            notificationMtus[device.address] = mtu
            main.post { onNotificationMtu?.invoke(device.address, mtu) }
        }

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            // The advertisement is not started again here: each start draws a new address, the computer took
            // it for another phone and linked again, every few seconds.
            if (newState == BluetoothProfile.STATE_CONNECTED) serverLinks.add(device.address)
            if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                partial.forget(device.address)
                synchronized(directParts) { directParts.remove(device.address) }
                directDisconnected?.invoke(device.address)
                notificationDevices.remove(device.address)
                notificationMtus.remove(device.address)
                main.post { onNotificationLink?.invoke(device.address, false) }
                serverLinks.remove(device.address)
                // The computer is done with us too: now our side of the link can go.
                if (doneReading.remove(device.address)) main.post { gattOf[device.address]?.let { runCatching { it.disconnect() } } }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun publish() {
        presence?.invoke()?.let { advertisedId = it }
        if (alternating && !advertiseOnly) return
        if (advertisePending) {
            // Stopped before Android finished starting it, the advertisement stays in the Bluetooth stack for
            // good with the old id: computers saw dead copies of the phone next to the live one.
            republish = true
            return
        }
        if (advertising) {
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
        if (!serverReady) return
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
            .addManufacturerData(COMPANY, advertPresence())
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
            advertStartedAt = SystemClock.elapsedRealtime()
            if (republish || !scanning || (alternating && !advertiseOnly)) {
                republish = false
                if (scanning && !(alternating && !advertiseOnly)) publish() else stopAdvertisement()
            }
        }

        override fun onStartFailure(errorCode: Int) {
            advertisePending = false
            if (republish) {
                republish = false
                if (scanning) main.postDelayed({ if (scanning) advertise() }, ADVERT_GAP_MS)
                return
            }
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
        return RadioModes.infoDue(known, compactAt[id], now)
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
        val expected = RadioModes.guidOrder(SERVICE)
        return expected.indices.all { raw[start + it] == expected[it] }
    }

    /**
     * What the scan lets through, any one of them: the Nexus service, Nexus presence data, or (Android 13 and
     * later) the service written in GUID byte order. These are the only advertisements the scan callback acts on,
     * so the radio filters out the rest instead of waking Nexus for every Bluetooth device around.
     */
    private fun scanFilters(): List<ScanFilter> {
        val filters = mutableListOf(
            ScanFilter.Builder().setServiceUuid(ParcelUuid(SERVICE)).build(),
            ScanFilter.Builder().setManufacturerData(COMPANY, ByteArray(0)).build(),
        )
        if (Build.VERSION.SDK_INT >= 33) {
            val guid = RadioModes.guidOrder(SERVICE)
            for (type in intArrayOf(0x06, 0x07)) {
                filters.add(ScanFilter.Builder().setAdvertisingDataTypeWithData(type, guid, ByteArray(guid.size) { -1 }).build())
            }
        }
        return filters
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
        private const val RELEASE_WAIT_MS = 3_000L
        /** ScanCallback.SCAN_FAILED_SCANNING_TOO_FREQUENTLY, public only from Android 13. */
        private const val SCAN_FAILED_SCANNING_TOO_FREQUENTLY = 6
        /** The manufacturer id of Nexus presence data, "NX". */
        private const val COMPANY = 0x4E58
        val SERVICE: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757301")
        val INFO: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757302")
        val FIND: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757303")
        private val LINK = UUID.fromString("E7584E58-5553-426C-4500-4E6578757304")
        val NOTIFICATIONS: UUID = UUID.fromString("E7584E58-5553-426C-4500-4E6578757305")
        private val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

        internal fun linuxPresence(data: ByteArray): NearbyAdvertisement? {
            if (data.size != 21 || data[20] != 0.toByte()) return null
            return parse(data, null)?.takeIf { it.platform == "linux" }?.copy(name = "")
        }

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
