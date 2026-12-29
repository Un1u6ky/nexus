package nexus.android.core

import android.os.Handler
import android.os.Looper
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

class NexusClient {
    private var handle = 0L
    private val main = Handler(Looper.getMainLooper())
    private val latestProgress = ConcurrentHashMap<UUID, NexusEvent.TransferProgress>()
    private val progressPumping = AtomicBoolean(false)

    @Volatile var onEvent: ((NexusEvent) -> Unit)? = null
    @Volatile var onMedia: ((NexusMedia) -> Unit)? = null
    /** Sound from a computer, on the core's thread. */
    @Volatile var onStreamAudio: ((NexusMedia.StreamAudio) -> Unit)? = null

    fun open(dataDir: String, deviceName: String, saveDir: String) {
        KeyVault.setAsideForeignIdentity(java.io.File(dataDir))
        handle = nativeCreate(dataDir, deviceName, saveDir, 0, 0, 0)
    }

    @Synchronized fun close() {
        val current = handle
        if (current == 0L) return
        handle = 0
        nativeStop(current)
        nativeDestroy(current)
    }

    fun start(): Int = nativeStart(handle)

    fun port(): Int = nativePort(handle)

    fun setCapabilities(names: String) = nativeSetCapabilities(handle, names)

    fun identity(): NexusIdentity {
        val parts = nativeIdentity(handle).split('\t')
        if (parts.size < 3) throw NexusException(5, "Nexus could not read this phone.")
        return NexusIdentity(UUID.fromString(parts[0]), parts[1], parts[2])
    }

    fun devices(): List<NexusDevice> {
        val text = nativeDevices(handle)
        if (text.isEmpty()) return emptyList()
        return text.split('\n').mapNotNull { line ->
            val parts = line.split('\t')
            if (parts.size < 11) return@mapNotNull null
            val id = runCatching { UUID.fromString(parts[0]) }.getOrNull() ?: return@mapNotNull null
            // An active direct route wins over a LAN sighting: on a Wi-Fi Direct group both can be true,
            // and the app then showed "LAN" instead of "Nexus Direct" for the whole session.
            val direct = directActive(id)
            NexusDevice(
                id = id,
                name = parts[1],
                platform = parts[2],
                host = parts[3],
                port = parts[4].toIntOrNull() ?: 0,
                fingerprint = parts[5],
                capabilities = parts[6].split(',').filter { it.isNotEmpty() },
                trust = parts[7].toIntOrNull() ?: TRUST_UNKNOWN,
                online = parts[8] != "0",
                bluetooth = parts[9] != "0",
                lan = parts[10] != "0" && !direct,
                direct = direct,
            )
        }
    }

    fun trusted(): List<TrustedDevice> {
        val text = nativeTrusted(handle)
        if (text.isEmpty()) return emptyList()
        return text.split('\n').mapNotNull { line ->
            val parts = line.split('\t')
            if (parts.size < 4) return@mapNotNull null
            val id = runCatching { UUID.fromString(parts[0]) }.getOrNull() ?: return@mapNotNull null
            val trust = when (parts[3]) {
                "trusted" -> TRUST_TRUSTED
                "blocked" -> TRUST_BLOCKED
                else -> TRUST_UNKNOWN
            }
            TrustedDevice(id, parts[1], parts[2], trust, if (parts.size >= 5) parts[4] else "")
        }
    }

    fun noteNearby(id: UUID, name: String, platform: String, fingerprint: String, hosts: String, port: Int, source: Int) {
        nativeNoteNearby(handle, uuidBytes(id), name, platform, fingerprint, hosts, port, source)
    }

    /** The rotating id to advertise instead of the device id. Ask again before each advertisement. */
    fun presenceId(): UUID? = runCatching { UUID.fromString(nativePresenceId(handle)) }.getOrNull()

    /** The trusted device behind an advertised id. Anyone else's id comes back unchanged. */
    fun resolvePresence(id: UUID): UUID = runCatching { UUID.fromString(nativeResolvePresence(handle, uuidBytes(id))) }.getOrDefault(id)

    fun beginDirect(peer: UUID, host: Boolean): Pair<ByteArray, ByteArray> {
        val data = nativeDirectBegin(handle, uuidBytes(peer), host)
        return data.copyOf(16) to data.copyOfRange(16, 33)
    }
    fun directStep(attempt: ByteArray, packet: ByteArray): ByteArray = nativeDirectStep(handle, attempt, packet)
    fun directCredentials(attempt: ByteArray): Pair<String, String> {
        val bytes = nativeDirectCredentials(handle, attempt)
        return try {
            bytes.decodeToString(0, 33).trimEnd('\u0000') to bytes.decodeToString(33).trimEnd('\u0000')
        } finally { bytes.fill(0) }
    }
    fun openDirect(attempt: ByteArray, local: ByteArray, host: ByteArray, network: Long) =
        uuidOf(nativeDirectOpen(handle, attempt, local, host, network))
    fun cancelDirect(attempt: ByteArray) = nativeDirectEnd(handle, attempt, false)
    fun closeDirect(peer: UUID) = nativeDirectEnd(handle, uuidBytes(peer), true)
    enum class DirectPlan { UNAVAILABLE, LAN, APPLE, HOST, JOIN, JOIN_WINDOWS, CONNECTED }
    fun directPlan(peer: UUID, canHost: Boolean = true, preferJoin: Boolean = false, requested: Boolean = false) =
        DirectPlan.entries[nativeDirectPlan(handle, uuidBytes(peer), canHost, preferJoin, requested)]
    fun pollDirect(peer: UUID, busy: Boolean) = nativeDirectPoll(handle, uuidBytes(peer), busy)
    private external fun nativeDirectPlan(handle: Long, id: ByteArray, canHost: Boolean, preferJoin: Boolean, requested: Boolean): Int
    private external fun nativeDirectPoll(handle: Long, id: ByteArray, busy: Boolean): Boolean
    fun directActive(peer: UUID) = nativeDirectActive(handle, uuidBytes(peer))

    /** First-contact pairing over a BLE GATT pipe. Keep pumping pairDirect until it returns a peer. */
    fun presenceRefreshCandidate(): UUID? = nativePresenceRefreshCandidate(handle)?.let { uuidOf(it) }
    fun beginDirectPair(seen: UUID, outgoing: Boolean, refresh: Boolean = false): ByteArray {
        val mode = (if (refresh) 2 else 0) + (if (outgoing) 1 else 0)
        return uuidBytes(UUID.fromString(nativeDirectPairBegin(handle, uuidBytes(seen), mode)))
    }

    fun pairDirect(attempt: ByteArray, input: ByteArray, limit: Int = 19): Pair<ByteArray, UUID?> {
        val raw = nativeDirectPairIo(handle, attempt, input, limit.coerceIn(19, 128))
        if (raw.size < 16) return ByteArray(0) to null
        val peerBytes = raw.copyOfRange(0, 16)
        val done = peerBytes.any { it.toInt() != 0 }
        return raw.copyOfRange(16, raw.size) to if (done) uuidOf(peerBytes) else null
    }

    private external fun nativePresenceRefreshCandidate(handle: Long): ByteArray?
    private external fun nativeDirectPairBegin(handle: Long, seen: ByteArray, mode: Int): String
    private external fun nativeDirectPairIo(handle: Long, attempt: ByteArray, input: ByteArray, limit: Int): ByteArray

    /** Route and measured quality without blocking. */
    fun quality(peer: UUID): ConnectionQuality? = nativeQuality(handle, uuidBytes(peer))?.let(::connectionQuality)

    /** Connects the session if needed and pings the device. Blocks; call off the UI thread. */
    fun measureQuality(peer: UUID): ConnectionQuality? = nativeMeasureQuality(handle, uuidBytes(peer))?.let(::connectionQuality)

    private fun connectionQuality(values: IntArray): ConnectionQuality {
        require(values.size >= 9)
        return ConnectionQuality(
            route = DirectPlan.entries.getOrElse(values[0]) { DirectPlan.UNAVAILABLE },
            direct = values[1] != 0,
            lan = values[2] != 0,
            bluetooth = values[3] != 0,
            online = values[4] != 0,
            session = values[5] != 0,
            rttMs = values[6],
            resumes = values[7],
            resumeFailures = values[8],
        )
    }

    private external fun nativeQuality(handle: Long, id: ByteArray): IntArray?
    private external fun nativeMeasureQuality(handle: Long, id: ByteArray): IntArray?

    private external fun nativeDirectBegin(handle: Long, peer: ByteArray, host: Boolean): ByteArray
    private external fun nativeDirectStep(handle: Long, attempt: ByteArray, packet: ByteArray): ByteArray
    private external fun nativeDirectCredentials(handle: Long, attempt: ByteArray): ByteArray
    private external fun nativeDirectOpen(handle: Long, attempt: ByteArray, local: ByteArray, host: ByteArray, network: Long): ByteArray
    private external fun nativeDirectEnd(handle: Long, id: ByteArray, active: Boolean)
    private external fun nativeDirectActive(handle: Long, id: ByteArray): Boolean

    fun connectDevice(id: UUID): UUID = UUID.fromString(nativeConnectDevice(handle, uuidBytes(id)))

    fun sendFile(id: UUID, path: String): String = nativeSendFile(handle, uuidBytes(id), path)

    fun sendClipboard(id: UUID, text: String) = nativeSendClipboard(handle, uuidBytes(id), text)

    fun sendClipboardImage(id: UUID, bytes: ByteArray) = nativeSendClipboardImage(handle, uuidBytes(id), bytes)

    fun requestStatus(id: UUID) = nativeRequestStatus(handle, uuidBytes(id))

    fun replyStatus(id: UUID, model: String, system: String, percent: Int, state: String) {
        nativeReplyStatus(handle, uuidBytes(id), model, system, percent, state)
    }

    fun cancel() = nativeCancel(handle)

    fun cancelTransfer(id: UUID) = nativeCancelTransfer(handle, uuidBytes(id))

    fun decidePairing(id: UUID, accept: Boolean) = nativeDecidePairing(handle, uuidBytes(id), if (accept) 1 else 0)

    fun decideTransfer(id: UUID, accept: Boolean) = nativeDecideTransfer(handle, uuidBytes(id), if (accept) 1 else 0)

    fun rename(name: String) = nativeRename(handle, name)

    fun setSaveDir(path: String) = nativeSetSaveDir(handle, path)

    fun removeTrust(id: UUID) = nativeRemoveTrust(handle, uuidBytes(id))

    fun block(id: UUID) = nativeBlock(handle, uuidBytes(id))

    fun mediaReady(width: Int, height: Int, fps: Int, sampleRate: Int, channels: Int) {
        nativeMediaReady(handle, width, height, fps, sampleRate, channels)
    }

    fun sendMedia(video: Boolean, flags: Int, timestampUs: Long, bytes: ByteArray) {
        nativeSendMedia(handle, if (video) 1 else 0, flags, timestampUs, bytes)
    }

    fun stopMedia(reason: String = "stop") = nativeStopMedia(handle, reason)

    fun sealFind(play: Boolean): ByteArray = nativeSealFind(handle, if (play) 1 else 0)

    fun openFind(packet: ByteArray): Boolean = nativeOpenFind(handle, packet)

    /** Opens a Find packet and gives the trusted device that sealed it as well; null when it does not open. */
    fun openFindFrom(packet: ByteArray): Pair<Boolean, UUID>? {
        val opened = nativeOpenFindFrom(handle, packet) ?: return null
        return Pair(opened[0].toInt() == 1, uuidOf(opened.copyOfRange(1, 17)))
    }

    /** Sends a sealed Find device packet over the LAN session. Bluetooth sends the same packet on its own. */
    fun sendFind(id: UUID, packet: ByteArray) = nativeSendFind(handle, uuidBytes(id), packet)

    /** One feature message (JSON, see protocol.md) to a trusted device that announced the feature. Returns at once. */
    fun sendFeature(id: UUID, json: String) = nativeSendFeature(handle, uuidBytes(id), json)
    @Synchronized fun writeInput(id: UUID, json: String) = nativeWriteInput(handle, uuidBytes(id), json)

    /** Sends this phone's sound to a computer: PCM Int16 interleaved, 44100 or 48000 Hz, 1 or 2 channels. */
    fun streamOpen(host: String, port: Int, sampleRate: Int, channels: Int) = nativeStreamOpen(handle, host, port, sampleRate, channels)

    fun streamSend(timestampUs: Long, bytes: ByteArray) = nativeStreamSend(handle, timestampUs, bytes)

    /** Ends the sound stream, whichever side opened it. */
    fun streamStop() = nativeStreamStop(handle)

    /** The core's key for one screen session with a trusted computer, or null when it is not trusted. */
    fun udpKey(id: UUID, context: ByteArray): ByteArray? = nativeUdpKey(handle, uuidBytes(id), context)?.takeIf { it.size == 32 }

    @Suppress("unused")
    private fun onNativeEvent(
        kind: Int,
        device: ByteArray,
        transfer: ByteArray,
        name: String,
        platform: String,
        fingerprint: String,
        sha: String,
        message: String,
        done: Long,
        total: Long,
        speed: Long,
        eta: Long,
        model: String,
        systemName: String,
        batteryState: String,
        batteryPercent: Int,
    ) {
        val deviceId = uuidOf(device)
        val transferId = uuidOf(transfer)
        val event: NexusEvent = when (kind) {
            1 -> NexusEvent.DeviceFound(deviceId, name, platform)
            9 -> NexusEvent.DeviceLost(deviceId)
            5 -> NexusEvent.PairingRequested(deviceId, name, platform, fingerprint, message)
            20 -> NexusEvent.PairingCode(deviceId, name, platform, message)
            11 -> NexusEvent.PairingCompleted(deviceId)
            21 -> NexusEvent.PairingRejected(deviceId)
            10 -> NexusEvent.TrustChanged(deviceId, message)
            8 -> NexusEvent.TransferRequested(deviceId, transferId, name, total, message)
            2 -> NexusEvent.TransferProgress(transferId, deviceId, name, done, total, speed, eta)
            3 -> NexusEvent.TransferCompleted(transferId, sha, message.split('\n').filter { it.isNotEmpty() })
            4 -> NexusEvent.TransferFailed(transferId, sanitize(message, "The transfer failed."))
            12 -> NexusEvent.TransferCancelled(transferId)
            13 -> NexusEvent.Clipboard(deviceId, message)
            14 -> NexusEvent.ClipboardImage(deviceId, message)
            15 -> NexusEvent.DeviceStatusRequested(deviceId)
            16 -> NexusEvent.DeviceStatus(deviceId, model, systemName, batteryState, batteryPercent)
            18 -> NexusEvent.Find(deviceId, hexBytes(message))
            19 -> NexusEvent.Feature(deviceId, name, message)
            6 -> NexusEvent.Error(sanitize(message, "Something went wrong."))
            else -> NexusEvent.Other
        }
        publish(event)
    }

    private fun hexBytes(text: String): ByteArray {
        if (text.length % 2 != 0) return ByteArray(0)
        return ByteArray(text.length / 2) { index -> text.substring(index * 2, index * 2 + 2).toInt(16).toByte() }
    }

    /** Chunks arrive faster than the screen can draw. Keep the newest count for each transfer and paint it on a steady tick. */
    private fun publish(event: NexusEvent) {
        if (event is NexusEvent.TransferProgress) {
            latestProgress[event.transfer] = event
            if (progressPumping.compareAndSet(false, true)) main.post(pumpProgress)
            return
        }
        main.post { onEvent?.invoke(event) }
    }

    private val pumpProgress = object : Runnable {
        override fun run() {
            try {
                val ready = ArrayList<NexusEvent.TransferProgress>()
                for (id in latestProgress.keys) {
                    latestProgress.remove(id)?.let { ready.add(it) }
                }
                ready.forEach { event ->
                    try {
                        onEvent?.invoke(event)
                    } catch (_: Throwable) {
                    }
                }
            } finally {
                if (latestProgress.isNotEmpty()) {
                    main.postDelayed(this, 32)
                } else {
                    progressPumping.set(false)
                    if (latestProgress.isNotEmpty() && progressPumping.compareAndSet(false, true)) {
                        main.post(this)
                    }
                }
            }
        }
    }

    private fun mediaDevice(bytes: ByteArray): UUID? {
        if (bytes.size != 16) return null
        val buffer = ByteBuffer.wrap(bytes)
        return UUID(buffer.long, buffer.long)
    }

    @Suppress("unused")
    private fun onNativeMedia(
        kind: Int,
        flags: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        fps: Int,
        sampleRate: Int,
        channels: Int,
        bytes: ByteArray,
    ) {
        val event = when (kind) {
            1 -> NexusMedia.Opened(mediaDevice(bytes), flags and 1 != 0, flags and 2 != 0, width, height, fps)
            5 -> NexusMedia.Stopped
            6 -> NexusMedia.KeyframeWanted
            7 -> NexusMedia.StreamOpened(mediaDevice(bytes), sampleRate, channels)
            8 -> NexusMedia.StreamAudio(timestampUs, bytes)
            9 -> NexusMedia.StreamStopped(bytes.decodeToString())
            else -> NexusMedia.Other
        }
        val handler = onMedia
        // Sound blocks go straight to the player's own queue. The main thread would add its own delay.
        if (event is NexusMedia.StreamAudio) {
            onStreamAudio?.invoke(event) ?: main.post { handler?.invoke(event) }
            return
        }
        main.post { handler?.invoke(event) }
    }

    private external fun nativeCreate(data: String, name: String, save: String, pair: Int, files: Int, loop: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeStart(handle: Long): Int
    private external fun nativeStop(handle: Long)
    private external fun nativePort(handle: Long): Int
    private external fun nativeSetCapabilities(handle: Long, names: String)
    private external fun nativeIdentity(handle: Long): String
    private external fun nativeDevices(handle: Long): String
    private external fun nativeTrusted(handle: Long): String
    private external fun nativeNoteNearby(handle: Long, id: ByteArray, name: String, platform: String, fingerprint: String, hosts: String, port: Int, source: Int)
    private external fun nativeConnectDevice(handle: Long, id: ByteArray): String
    private external fun nativePresenceId(handle: Long): String
    private external fun nativeResolvePresence(handle: Long, id: ByteArray): String
    private external fun nativeSendFile(handle: Long, id: ByteArray, path: String): String
    private external fun nativeSendClipboard(handle: Long, id: ByteArray, text: String)
    private external fun nativeSendClipboardImage(handle: Long, id: ByteArray, bytes: ByteArray)
    private external fun nativeRequestStatus(handle: Long, id: ByteArray)
    private external fun nativeReplyStatus(handle: Long, id: ByteArray, model: String, system: String, percent: Int, state: String)
    private external fun nativeCancel(handle: Long)
    private external fun nativeCancelTransfer(handle: Long, id: ByteArray)
    private external fun nativeDecidePairing(handle: Long, id: ByteArray, accept: Int)
    private external fun nativeDecideTransfer(handle: Long, id: ByteArray, accept: Int)
    private external fun nativeRename(handle: Long, name: String)
    private external fun nativeSetSaveDir(handle: Long, path: String)
    private external fun nativeRemoveTrust(handle: Long, id: ByteArray)
    private external fun nativeBlock(handle: Long, id: ByteArray)
    private external fun nativeMediaReady(handle: Long, width: Int, height: Int, fps: Int, rate: Int, channels: Int)
    private external fun nativeSendMedia(handle: Long, video: Int, flags: Int, timestamp: Long, bytes: ByteArray)
    private external fun nativeStopMedia(handle: Long, reason: String)
    private external fun nativeSealFind(handle: Long, play: Int): ByteArray
    private external fun nativeOpenFind(handle: Long, packet: ByteArray): Boolean
    private external fun nativeOpenFindFrom(handle: Long, packet: ByteArray): ByteArray?
    private external fun nativeSendFind(handle: Long, id: ByteArray, packet: ByteArray)
    private external fun nativeSendFeature(handle: Long, id: ByteArray, json: String)
    private external fun nativeWriteInput(handle: Long, id: ByteArray, json: String)
    private external fun nativeStreamOpen(handle: Long, host: String, port: Int, rate: Int, channels: Int)
    private external fun nativeStreamSend(handle: Long, timestamp: Long, bytes: ByteArray)
    private external fun nativeStreamStop(handle: Long)
    private external fun nativeUdpKey(handle: Long, id: ByteArray, context: ByteArray): ByteArray?

    companion object {
        init {
            System.loadLibrary("nexus_ffi")
            System.loadLibrary("nexus_jni")
        }

        private fun sanitize(message: String, fallback: String): String {
            var text = message
            val prefix = "invalid argument: "
            if (text.lowercase().startsWith(prefix)) text = text.substring(prefix.length)
            val lower = text.lowercase()
            if (lower.contains("panic") || lower.contains("rust") || text.contains("/")) return fallback
            return text.ifEmpty { fallback }
        }
    }
}
