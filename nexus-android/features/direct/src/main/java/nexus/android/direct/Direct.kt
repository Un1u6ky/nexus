package nexus.android.direct

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.net.Inet4Address
import java.net.InetAddress
import java.util.UUID
import java.util.concurrent.Executors
import nexus.android.core.NexusClient
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.uuidBytes
import nexus.android.core.uuidOf

internal const val FAILED = "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices."
internal fun eligible(device: NexusDevice) = device.platform in listOf("windows", "macos", "android", "ios", "linux") && device.trust == TRUST_TRUSTED &&
    device.online && device.bluetooth && !device.lan && !device.direct

/** A single Android Wi-Fi reservation. GATT calls run on Binder threads, network callbacks on main. */
class Direct(
    private val context: Context,
    private val core: NexusClient,
    private val busy: () -> Boolean,
    private val device: (UUID) -> android.bluetooth.BluetoothDevice?,
) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private var callback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var attempt: ByteArray? = null
    private var owner: String? = null
    private var reply: ByteArray? = null
    private var expires = 0L
    private var group: DirectGroup? = null
    data class Consent(val id: UUID, val name: String)
    var consent by mutableStateOf<Consent?>(null)
        private set
    private var decision: ((Boolean) -> Unit)? = null
    private var lastWake = -10000L
    private var peer: UUID? = null
    private var incomingPeer: UUID? = null
    @Volatile private var connected: UUID? = null
    private var generation = 0
    private var closed = false
    private var idle = 0L
    internal var status by mutableStateOf<String?>(null)
        private set
    internal var running by mutableStateOf(false)
        private set

    @Synchronized fun decide(allowed: Boolean) {
        val pending = decision
        decision = null
        consent = null
        pending?.invoke(allowed)
    }

    private fun confirm(id: UUID, action: (Boolean) -> Unit) {
        main.post {
            if (consent != null || closed) { action(false); return@post }
            val name = core.trusted().firstOrNull { it.id == id && it.trust == TRUST_TRUSTED }?.name
            if (name == null) { action(false); return@post }
            val prompt = Consent(id, name)
            consent = prompt
            decision = action
            main.postDelayed({ if (consent == prompt) decide(false) }, 20000)
        }
    }

    @Synchronized fun stop(message: String? = null) {
        generation++
        decision = null
        consent = null
        group?.stop()
        group = null
        attempt?.let(core::cancelDirect)
        connected?.let(core::closeDirect)
        attempt = null
        connected = null
        peer = null
        incomingPeer = null
        owner = null
        reply = null
        callback?.let { try { manager.unregisterNetworkCallback(it) } catch (_: IllegalArgumentException) { } }
        callback = null
        running = false
        main.removeCallbacks(checkIdle)
        status = message
    }

    // Queue destruction behind the blocking Rust handshake, never block the UI on it.
    @Synchronized fun close() {
        if (closed) return
        closed = true
        stop()
        worker.execute { core.close() }
        worker.shutdown()
    }

    @Synchronized fun start(target: UUID, requestedByClient: Boolean = false) {
        if (closed || running) return
        if (attempt != null && SystemClock.elapsedRealtime() < expires) return
        stop()
        if (busy()) { status = "Finish the active session before changing Wi-Fi."; return }
        running = true
        main.removeCallbacks(checkIdle)
        main.postDelayed(checkIdle, 2000)
        peer = target
        idle = SystemClock.elapsedRealtime()
        val token = ++generation
        val selected = runCatching { core.devices().first { it.id == target && eligible(it) } }.getOrNull()
        if (selected == null || Build.VERSION.SDK_INT < 29 || (requestedByClient && selected.platform !in listOf("ios", "macos", "linux"))) {
            stop(FAILED)
            return
        }
        status = "Waiting for the other device to allow this connection."
        runCatching {
            val host = DirectGroup(context, core, target, requestedByClient, selected.platform == "windows", busy,
                { key, address -> open(token, key, address, address) }, { stop(FAILED) },
                { group = null })
            group = host
            host.start(checkNotNull(device(target)))
        }.onFailure { stop(FAILED) }
        main.postDelayed({ if (generation == token && connected == null) stop(FAILED) }, if (selected.platform == "ios" || selected.platform == "windows") 110000L else 60000L)
    }

    // A wake-up only asks us to contact the selected iOS peripheral. It cannot
    // create a group without the reverse GATT exchange and the core's proofs.
    private fun wake(bytes: ByteArray, now: Long): Boolean {
        if (bytes.size != 17 || running || attempt != null || now - lastWake < 10000) return false
        val seen = uuidOf(bytes.copyOfRange(1, 17))
        val id = core.resolvePresence(seen)
        if (id == seen || device(id) == null || core.devices().none {
                it.id == id && it.platform in listOf("ios", "macos", "linux") && eligible(it)
            }) return false
        lastWake = now
        // Let iOS finish the write and release its central connection before reversing roles.
        main.postDelayed({
            if (!closed && !running) confirm(id) { allowed ->
                if (allowed && !closed && !running) start(id, requestedByClient = true)
            }
        }, 500)
        return true
    }

    @Synchronized fun read(address: String): ByteArray? {
        if (closed || Build.VERSION.SDK_INT < 29) return null
        if (owner != null && SystemClock.elapsedRealtime() < expires) return reply.takeIf { owner == address }
        return core.presenceId()?.let(::uuidBytes)
    }

    @Synchronized fun write(address: String, bytes: ByteArray): Boolean {
        if (closed || Build.VERSION.SDK_INT < 29 || bytes.isEmpty() || callback != null || group != null) return false
        val now = SystemClock.elapsedRealtime()
        if (owner != null && now >= expires) {
            attempt?.let(core::cancelDirect)
            attempt = null
            owner = null
            reply = null
        }
        if (owner != null && owner != address) return false
        return runCatching {
            val kind = bytes[0].toInt()
            if (kind == 0x14) return wake(bytes, now)
            if (kind == 0x10 || kind == 0x11 || kind == 0x13) {
                if (bytes.size !in 17..65 || attempt != null) return false
                val seen = uuidOf(bytes.copyOfRange(1, 17))
                val id = core.resolvePresence(seen)
                if (id == seen || (peer != id && (running || kind == 0x10)) || busy()) return false
                val platform = if (kind == 0x13) "android" else "windows"
                val host = core.trusted().firstOrNull { it.id == id && it.trust == TRUST_TRUSTED && it.platform == platform }
                    ?: return false
                core.noteNearby(seen, host.name, host.platform, "", "", 0, nexus.android.core.NEARBY_BLUETOOTH)
                if (core.devices().none { it.id == id && eligible(it) }) return false
                incomingPeer = id
                attempt = core.beginDirect(id, false).first
                owner = address
                reply = byteArrayOf(1)
                expires = now + 25000
                return true
            }
            val key = attempt ?: return false
            if (kind !in listOf(1, 3, 5) || bytes.size != (if (kind == 5) 21 else 17)) return false
            if (kind == 5 && reply?.firstOrNull() == 0x12.toByte()) return false
            val proof = core.directStep(key, bytes.copyOf(17))
            if (kind == 3 && !(running && peer == incomingPeer)) {
                val trustedPeer = incomingPeer ?: return false
                reply = byteArrayOf(0x12)
                confirm(trustedPeer) { allowed ->
                    synchronized(this@Direct) {
                        if (attempt === key) {
                            if (allowed) reply = proof
                            else stop()
                        }
                    }
                }
            } else reply = proof
            if (kind == 5) {
                val credentials = core.directCredentials(key)
                val host = bytes.copyOfRange(17, 21)
                main.post {
                    if (attempt === key && !closed) {
                        if (busy()) stop("Finish the active session before changing Wi-Fi.")
                        else join(key, credentials, host)
                    }
                }
            }
            true
        }.getOrElse {
            attempt?.let(core::cancelDirect)
            attempt = null
            owner = null
            reply = null
            false
        }
    }

    @android.annotation.TargetApi(29)
    @Synchronized private fun join(key: ByteArray, credentials: Pair<String, String>, host: ByteArray) {
        if (attempt !== key || closed) return
        running = true
        main.removeCallbacks(checkIdle)
        main.postDelayed(checkIdle, 2000)
        status = "Confirm the Wi-Fi connection."
        val token = ++generation
        val destination = InetAddress.getByAddress(host)
        val requestCallback = object : ConnectivityManager.NetworkCallback() {
            var opening = false
            override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
                if (generation != token || opening) return
                val local = properties.linkAddresses.firstOrNull {
                    it.address is Inet4Address && properties.routes.any { route -> !route.isDefaultRoute && route.matches(destination) }
                }?.address ?: return
                opening = true
                open(token, key, local.address, host)
            }
            override fun onUnavailable() { if (generation == token) stop(FAILED) }
            override fun onLost(network: Network) { if (generation == token) stop() }
        }
        callback = requestCallback
        runCatching {
            val spec = WifiNetworkSpecifier.Builder().setSsid(credentials.first).setWpa2Passphrase(credentials.second).build()
            val request = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).setNetworkSpecifier(spec).build()
            manager.requestNetwork(request, requestCallback, main, 28000)
            main.postDelayed({ if (generation == token && connected == null) stop(FAILED) }, 32000)
        }.onFailure { stop(FAILED) }
    }

    private fun open(token: Int, key: ByteArray, local: ByteArray, host: ByteArray) {
        worker.execute {
            val result = runCatching { core.openDirect(key, local, host) }.getOrNull()
            synchronized(this@Direct) {
                if (closed || generation != token) {
                    result?.let(core::closeDirect)
                    return@execute
                }
                connected = result
            }
            main.post {
                if (generation != token) return@post
                if (result == null) stop(FAILED)
                else {
                    idle = SystemClock.elapsedRealtime()
                    status = "Nexus Direct connected"
                }
            }
        }
    }

    private val checkIdle = object : Runnable {
        override fun run() {
            poll()
            if (running) main.postDelayed(this, 2000)
        }
    }

    private fun poll() {
        if (closed || !running) return
        val now = SystemClock.elapsedRealtime()
        if (busy()) idle = now
        connected?.let { if (!core.directActive(it) || now - idle >= 120000) stop() }
    }
}
