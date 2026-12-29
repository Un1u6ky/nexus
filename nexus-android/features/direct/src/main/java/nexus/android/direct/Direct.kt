package nexus.android.direct

import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.net.wifi.WifiManager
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

// A Linux or Android host can answer our request with its normal host probe.
internal fun hostPlatform(kind: Int, requested: Boolean): String? = when (kind) {
    0x10 -> if (requested) "windows" else null
    0x11 -> "windows"
    0x13 -> "android"
    0x15 -> if (requested) "linux" else null
    else -> null
}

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
    private var statusPeer: UUID? = null
    private var incomingPeer: UUID? = null
    @Volatile private var connected: UUID? = null
    private var joinedNetwork: Network? = null
    fun networkFor(id: UUID): Network? = joinedNetwork.takeIf { connected == id }
    private var generation = 0
    private var closed = false
    private var onReady: ((Boolean) -> Unit)? = null
    private var pairAttempt: ByteArray? = null
    private var refreshingPresence = false
    private var pairLimit = 19
    private var pairing: DirectPairing? = null
    /** Called on the main thread when a pairing over BLE finishes on either side. */
    var onPaired: ((UUID) -> Unit)? = null
    internal var status by mutableStateOf<String?>(null)
        private set
    internal var running by mutableStateOf(false)
        private set

    @Synchronized internal fun activePeer(): UUID? = peer
    @Synchronized internal fun statusPeerId(): UUID? = statusPeer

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
            main.postDelayed({ if (consent === prompt) decide(false) }, 20000)
        }
    }

    @Synchronized fun stop(message: String? = null) {
        generation++
        val previousPeer = peer ?: statusPeer
        decision = null
        consent = null
        group?.stop()
        group = null
        pairing?.cancel()
        pairing = null
        attempt?.let(core::cancelDirect)
        pairAttempt?.let(core::cancelDirect)
        connected?.let(core::closeDirect)
        attempt = null
        pairAttempt = null
        connected = null
        joinedNetwork = null
        peer = null
        incomingPeer = null
        owner = null
        reply = null
        callback?.let { try { manager.unregisterNetworkCallback(it) } catch (_: IllegalArgumentException) { } }
        callback = null
        running = false
        main.removeCallbacks(checkIdle)
        statusPeer = if (message != null) previousPeer else null
        status = message
        complete(false)
    }

    @Synchronized fun refreshPresence() {
        expireOwner()
        if (closed || Build.VERSION.SDK_INT < 29 || pairing != null || running || attempt != null || group != null || owner != null || busy()) return
        val id = core.presenceRefreshCandidate() ?: return
        pair(id, refresh = true) {}
    }

    @Synchronized fun pair(id: UUID, refresh: Boolean = false, done: (Boolean) -> Unit) {
        if (closed || Build.VERSION.SDK_INT < 29 || pairing != null || running || attempt != null || group != null || owner != null) {
            done(false)
            return
        }
        val target = device(id)
        if (target == null) {
            done(false)
            return
        }
        var created: DirectPairing? = null
        created = DirectPairing(context, core, target, id, refresh) { ok, peer ->
            main.post {
                synchronized(this@Direct) {
                    if (pairing === created) pairing = null
                }
                if (ok && peer != null) onPaired?.invoke(peer)
                done(ok)
            }
        }
        pairing = created
        try {
            created.start()
        } catch (_: SecurityException) {
            created.cancel()
            pairing = null
            done(false)
        }
    }

    private fun complete(ok: Boolean) {
        val result = onReady ?: return
        onReady = null
        main.post { result(ok) }
    }

    @Synchronized fun forSend(target: UUID, done: (Boolean) -> Unit) {
        if (closed || onReady != null || (running && peer != target && connected != target)) {
            done(false)
            return
        }
        if (!running) start(target)
        when {
            connected == target || core.directPlan(target) == NexusClient.DirectPlan.LAN -> done(true)
            running && peer == target -> onReady = done
            else -> done(false)
        }
    }

    // Queue destruction behind the blocking Rust handshake, never block the UI on it.
    @Synchronized fun close() {
        if (closed) return
        closed = true
        stop()
        worker.execute { core.close() }
        worker.shutdown()
    }

    private fun canHost() = context.packageManager.hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT)

    private fun canKeepWifi(): Boolean = Build.VERSION.SDK_INT >= 31 && runCatching {
        val active = manager.getNetworkCapabilities(manager.activeNetwork)
        active?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true &&
            active.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
            context.getSystemService(WifiManager::class.java)?.isStaConcurrencyForLocalOnlyConnectionsSupported == true
    }.getOrDefault(false)

    @Synchronized fun start(target: UUID, requestedByClient: Boolean = false) {
        if (closed || running) return
        if (attempt != null && SystemClock.elapsedRealtime() < expires) return
        stop()
        if (busy()) { statusPeer = target; status = "Finish the active session before changing Wi-Fi."; return }
        peer = target
        running = true
        main.removeCallbacks(checkIdle)
        main.postDelayed(checkIdle, 2000)
        val token = ++generation
        val selected = runCatching { core.devices().first { it.id == target && eligible(it) } }.getOrNull()
        val hosting = canHost()
        val plan = core.directPlan(target, hosting, canKeepWifi(), requestedByClient)
        if (plan == NexusClient.DirectPlan.LAN || plan == NexusClient.DirectPlan.CONNECTED) {
            stop()
            return
        }
        if (selected == null || Build.VERSION.SDK_INT < 29 ||
            plan !in listOf(NexusClient.DirectPlan.HOST, NexusClient.DirectPlan.JOIN, NexusClient.DirectPlan.JOIN_WINDOWS) ||
            (requestedByClient && plan != NexusClient.DirectPlan.HOST)) {
            stop("The device is no longer available for Nexus Direct.")
            return
        }
        status = "Waiting for the other device to allow this connection."
        runCatching {
            val appleReply = requestedByClient && selected.platform in listOf("ios", "macos")
            val host = DirectGroup(context, core, target, selected.platform == "linux", appleReply, plan, hosting, busy,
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
        if (bytes.size != 17 || running || attempt != null || now - lastWake < 10000 || !canHost()) return false
        val seen = uuidOf(bytes.copyOfRange(1, 17))
        val id = core.resolvePresence(seen)
        if (id == seen || device(id) == null) return false
        val linux = core.trusted().firstOrNull { it.id == id && it.platform == "linux" && it.trust == TRUST_TRUSTED }
        if (linux != null) core.noteNearby(seen, linux.name, linux.platform, "", "", 0, nexus.android.core.NEARBY_BLUETOOTH)
        if (core.devices().none {
                it.id == id && it.platform in listOf("ios", "macos", "linux", "android") && eligible(it)
            }) return false
        lastWake = now
        // Let the requester release its central connection before reversing roles.
        val token = generation
        main.postDelayed({
            if (!closed && !running && token == generation) confirm(id) { allowed ->
                if (allowed && !closed && !running && token == generation) start(id, requestedByClient = true)
            }
        }, 500)
        return true
    }

    private fun expireOwner(now: Long = SystemClock.elapsedRealtime()) {
        if (owner == null || now < expires) return
        attempt?.let(core::cancelDirect)
        pairAttempt?.let(core::cancelDirect)
        attempt = null
        pairAttempt = null
        owner = null
        reply = null
        expires = 0
    }

    private fun failPairing() {
        pairAttempt?.let(core::cancelDirect)
        pairAttempt = null
        owner = null
        reply = null
        expires = 0
    }

    @Synchronized fun disconnected(address: String) {
        if (owner == address && (pairAttempt != null || reply?.contentEquals(byteArrayOf(0x21)) == true)) {
            failPairing()
        }
    }

    @Synchronized fun read(address: String): ByteArray? {
        if (closed || Build.VERSION.SDK_INT < 29) return null
        expireOwner()
        if (owner != null) {
            if (owner != address) return null
            return reply
        }
        return core.presenceId()?.let(::uuidBytes)
    }

    @Synchronized fun write(address: String, bytes: ByteArray): Boolean {
        if (closed || Build.VERSION.SDK_INT < 29 || bytes.isEmpty() || callback != null || group != null || pairing != null) return false
        expireOwner()
        if (owner != null && owner != address) return false
        val now = SystemClock.elapsedRealtime()
        return runCatching {
            val kind = bytes[0].toInt() and 0xff
            if (kind == 0x17 || kind == 0x18) {
                if (owner != null || attempt != null || pairAttempt != null || running || busy()) return false
                if (bytes.size != 17) return false
                val seen = uuidOf(bytes.copyOfRange(1, 17))
                val local = core.presenceId() ?: return false
                if (seen == local) return false
                refreshingPresence = kind == 0x18
                pairLimit = 19
                val key = core.beginDirectPair(seen, outgoing = false, refresh = refreshingPresence)
                pairAttempt = key
                owner = address
                reply = byteArrayOf(0x02)
                expires = SystemClock.elapsedRealtime() + if (refreshingPresence) 30_000L else 150_000L
                return true
            }
            if (kind == 0x20) {
                if (pairAttempt == null) {
                    return owner == address && bytes.size == 1 && reply?.contentEquals(byteArrayOf(0x21)) == true
                }
                val key = pairAttempt ?: return false
                if (owner != address || bytes.size > 129) return false
                pairLimit = maxOf(pairLimit, bytes.size - 1)
                val (output, done) = core.pairDirect(key, bytes.copyOfRange(1, bytes.size), pairLimit)
                if (!refreshingPresence) expires = SystemClock.elapsedRealtime() + 150_000L
                if (done != null) {
                    pairAttempt = null
                    reply = byteArrayOf(0x21)
                    expires = SystemClock.elapsedRealtime() + 5_000L
                    main.post { onPaired?.invoke(done) }
                } else {
                    reply = byteArrayOf(0x20) + output
                }
                return true
            }
            if (kind == 0x14) return wake(bytes, SystemClock.elapsedRealtime())
            if (kind in 0x10..0x15) {
                if (bytes.size !in 17..65 || attempt != null) return false
                val seen = uuidOf(bytes.copyOfRange(1, 17))
                val id = core.resolvePresence(seen)
                if (id == seen || (peer != id && running) || busy()) return false
                val platform = hostPlatform(kind, running && peer == id) ?: return false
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
            pairAttempt?.let(core::cancelDirect)
            attempt = null
            pairAttempt = null
            owner = null
            reply = null
            expires = 0
            false
        }
    }

    @android.annotation.TargetApi(29)
    @Synchronized private fun join(key: ByteArray, credentials: Pair<String, String>, host: ByteArray) {
        if (attempt !== key || closed) return
        peer = incomingPeer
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
                joinedNetwork = network
                open(token, key, local.address, host, network.networkHandle)
            }
            override fun onUnavailable() { if (generation == token) stop("Could not join the temporary Wi-Fi network.") }
            override fun onLost(network: Network) { if (generation == token) stop() }
        }
        callback = requestCallback
        runCatching {
            val spec = WifiNetworkSpecifier.Builder().setSsid(credentials.first).setWpa2Passphrase(credentials.second).build()
            val request = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).setNetworkSpecifier(spec).build()
            manager.requestNetwork(request, requestCallback, main, 28000)
            main.postDelayed({ if (generation == token && !requestCallback.opening) stop("The temporary network did not assign an IP address.") }, 32000)
        }.onFailure { stop("Could not join the temporary Wi-Fi network.") }
    }

    private fun open(token: Int, key: ByteArray, local: ByteArray, host: ByteArray, network: Long = 0) {
        worker.execute {
            val result = runCatching { core.openDirect(key, local, host, network) }.getOrNull()
            synchronized(this@Direct) {
                if (closed || generation != token) {
                    result?.let(core::closeDirect)
                    return@execute
                }
                connected = result
            }
            main.post {
                if (generation != token) return@post
                if (result == null) stop("Wi-Fi connected, but the secure session could not be established.")
                else {
                    status = "Nexus Direct connected"
                    complete(true)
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
        connected?.let { if (!core.pollDirect(it, busy())) stop() }
    }
}
