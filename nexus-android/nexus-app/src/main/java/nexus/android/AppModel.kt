package nexus.android

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import androidx.lifecycle.AndroidViewModel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import nexus.android.audio.AudioCapture
import nexus.android.camera.CameraCapture
import nexus.android.clipboard.ClipboardItem
import nexus.android.core.NEARBY_BLUETOOTH
import nexus.android.core.NexusClient
import nexus.android.core.NexusDevice
import nexus.android.core.NexusEvent
import nexus.android.core.NexusException
import nexus.android.core.NexusMedia
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TrustedDevice
import nexus.android.device.DeviceCard
import nexus.android.device.DeviceFacts
import nexus.android.device.phoneFacts
import nexus.android.files.TransferRow
import nexus.android.find.BluetoothNearby
import nexus.android.find.FindPeer
import nexus.android.find.FindTone

class PairingPrompt(val id: UUID, val name: String, val fingerprint: String)

class IncomingFile(val device: UUID, val transfer: UUID, val peer: String, val name: String, val bytes: Long)

class AppModel(app: Application) : AndroidViewModel(app) {
    var area by mutableStateOf("File transfer")
    var section by mutableStateOf("Nearby")
    var settingsOpen by mutableStateOf(false)
    var nameDraft by mutableStateOf("")
    var deviceName by mutableStateOf("Nexus")
    var devices by mutableStateOf(listOf<NexusDevice>())
    var trusted by mutableStateOf(listOf<TrustedDevice>())
    var logs by mutableStateOf(listOf<String>())
    var selectedId by mutableStateOf<UUID?>(null)
    var transfers by mutableStateOf(mapOf<UUID, TransferRow>())
    var status by mutableStateOf<String?>(null)
    var startupError by mutableStateOf<String?>(null)
    var pairing by mutableStateOf<PairingPrompt?>(null)
    var incoming by mutableStateOf<IncomingFile?>(null)
    var shareOpen by mutableStateOf(false)
    var clipboardEnabled by mutableStateOf(true)
    var clipboardHistory by mutableStateOf(listOf<ClipboardItem>())
    var cameraDetail by mutableStateOf("Not connected.")
    var cameraOn by mutableStateOf(false)
    var cameraConnected by mutableStateOf(false)
    var audioDetail by mutableStateOf("Not connected.")
    var microphoneOn by mutableStateOf(false)
    var microphoneConnected by mutableStateOf(false)
    var findPlaying by mutableStateOf(false)
    var savePath by mutableStateOf("")
    var keepAwake: ((Boolean) -> Unit)? = null

    private var client: NexusClient? = null
    private var radio: BluetoothNearby? = null
    private val tone = FindTone()
    private var camera: CameraCapture? = null
    private var audio: AudioCapture? = null
    private var selfId: UUID? = null
    private var started = false
    private var active = false
    private var wantActive = false
    private var pendingFind = false
    private var expectVideo = false
    private var expectAudio = false
    private var pendingVideo: Triple<Int, Int, Int>? = null
    private var pendingAudio = false
    private val details = HashMap<UUID, Pair<DeviceFacts, Long>>()
    private var detailTick by mutableStateOf(0)
    private var shareFiles = listOf<File>()
    private var multicast: WifiManager.MulticastLock? = null
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val poll = object : Runnable {
        override fun run() {
            if (!active) return
            refresh()
            main.postDelayed(this, 1000)
        }
    }

    val shareDevices: List<NexusDevice> get() = devices.filter { it.canSendFiles }
    val findPeers: List<FindPeer>
        get() = devices.filter { it.trust == TRUST_TRUSTED && it.online && it.id != selfId }.map { FindPeer(it.id, it.name) }
    val deviceCards: List<DeviceCard>
        get() {
            detailTick
            return devices.filter { it.trust == TRUST_TRUSTED && it.online && it.id != selfId }.map { device ->
                val saved = details[device.id]
                val shares = device.capabilities.isEmpty() || device.capabilities.contains("device-context") || saved != null
                DeviceCard(device.name, shares, saved?.first)
            }
        }
    val clipboardPeers: List<String>
        get() = devices.filter { it.trust == TRUST_TRUSTED && it.online && it.host.isNotEmpty() && it.port != 0 }.map { it.name }
    val localFacts: DeviceFacts get() = phoneFacts(getApplication())

    fun start() {
        if (started) return
        started = true
        val context = getApplication<Application>()
        val data = File(context.filesDir, "Nexus").apply { mkdirs() }
        val save = File(context.filesDir, "Downloads").apply { mkdirs() }
        savePath = save.absolutePath
        val wifi = context.getSystemService(WifiManager::class.java)
        multicast = wifi?.createMulticastLock("nexus")?.also {
            it.setReferenceCounted(false)
            it.acquire()
        }
        try {
            val core = NexusClient()
            core.onEvent = { apply(it) }
            core.onMedia = { applyMedia(it) }
            core.open(data.absolutePath, phoneName(context), save.absolutePath)
            core.setCapabilities("file-transfer,clipboard,device-context,battery")
            core.start()
            client = core
            val identity = core.identity()
            selfId = identity.id
            deviceName = identity.name
            nameDraft = identity.name
            val nearby = BluetoothNearby(context)
            nearby.onFind = { receiveFind(it) }
            nearby.onNearby = { sighting ->
                runCatching {
                    core.noteNearby(
                        sighting.id,
                        sighting.name,
                        sighting.platform,
                        "",
                        sighting.hosts,
                        sighting.listenPort,
                        NEARBY_BLUETOOTH,
                    )
                }
            }
            nearby.start(identity.id, identity.name, core.port())
            radio = nearby
            refresh()
            applyActive()
        } catch (error: Throwable) {
            startupError = when (error) {
                is NexusException -> error.userMessage()
                is UnsatisfiedLinkError -> "The Nexus core library is missing. Install Rust and the Android NDK, then rebuild."
                else -> error.message ?: "Nexus could not start."
            }
        }
    }

    fun setActive(value: Boolean) {
        wantActive = value
        if (started) applyActive()
    }

    private fun applyActive() {
        val next = wantActive
        if (active == next) return
        active = next
        if (next) {
            radio?.resume()
            main.removeCallbacks(poll)
            main.post(poll)
            refresh()
            if (pendingFind) beginFind()
        } else {
            main.removeCallbacks(poll)
            radio?.pause()
            stopPhoneMedia()
            tone.stop()
            findPlaying = false
        }
    }

    fun refresh() {
        val core = client ?: return
        try {
            devices = core.devices()
            trusted = core.trusted()
            if (area == "Device") requestDetails()
        } catch (error: NexusException) {
            status = error.userMessage()
        }
    }

    fun select(area: String) {
        this.area = area
        if (area == "Device") requestDetails()
    }

    fun renameDevice(name: String) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        runCatching { client?.rename(trimmed) }
        deviceName = trimmed
        radio?.rename(trimmed)
    }

    fun allowPairing() {
        val prompt = pairing ?: return
        runCatching { client?.decidePairing(prompt.id, true) }
        pairing = null
    }

    fun rejectPairing() {
        val prompt = pairing ?: return
        runCatching { client?.decidePairing(prompt.id, false) }
        pairing = null
    }

    fun acceptIncoming() {
        val offer = incoming ?: return
        runCatching { client?.decideTransfer(offer.transfer, true) }
        incoming = null
    }

    fun declineIncoming() {
        val offer = incoming ?: return
        runCatching { client?.decideTransfer(offer.transfer, false) }
        incoming = null
    }

    fun sendPicked(uris: List<Uri>) {
        val id = selectedId
        if (id == null) {
            status = "Choose a computer first."
            return
        }
        sendUris(uris, id)
    }

    fun receiveShare(uris: List<Uri>) {
        if (uris.isEmpty()) return
        shareFiles = uris.mapNotNull { copyUri(it) }
        if (shareFiles.isEmpty()) {
            status = "That file could not be read."
            return
        }
        shareOpen = true
    }

    fun sendShared(id: UUID) {
        shareOpen = false
        send(shareFiles, id)
        shareFiles = emptyList()
    }

    fun dismissShare() {
        shareOpen = false
        shareFiles = emptyList()
    }

    fun cancel(id: UUID) {
        client?.cancelTransfer(id)
    }

    fun dismiss(id: UUID) {
        transfers = transfers - id
    }

    fun removeTrust(id: UUID) {
        runCatching { client?.removeTrust(id) }
        refresh()
    }

    fun block(id: UUID) {
        runCatching { client?.block(id) }
        refresh()
    }

    fun pasteClipboard() {
        if (!clipboardEnabled) return
        val targets = clipboardTargets()
        if (targets.isEmpty()) {
            status = clipboardUnavailable()
            return
        }
        val clipboard = getApplication<Application>().getSystemService(ClipboardManager::class.java)
        val clip = clipboard?.primaryClip
        if (clip == null || clip.itemCount == 0) {
            status = "Copy text or a photo first, then paste."
            return
        }
        val item = clip.getItemAt(0)
        val uri = item.uri
        if (uri != null && clip.description?.hasMimeType("text/plain") != true) {
            val bytes = runCatching { readUri(uri) }.getOrNull()
            if (bytes != null) sendClipboardImage(bytes) else status = "Copy text or a photo first, then paste."
            return
        }
        val text = item.text?.toString() ?: item.coerceToText(getApplication()).toString()
        if (text.isBlank()) {
            status = "Copy text or a photo first, then paste."
            return
        }
        sendClipboard(text)
    }

    fun copyHistory(id: UUID) {
        val item = clipboardHistory.firstOrNull { it.id == id } ?: return
        val context = getApplication<Application>()
        val clipboard = context.getSystemService(ClipboardManager::class.java) ?: return
        val image = item.image
        val text = item.text
        if (image != null) {
            writeImage(image)
        } else if (!text.isNullOrEmpty()) {
            clipboard.setPrimaryClip(ClipData.newPlainText("Nexus", text))
        }
        clipboardHistory = listOf(item) + clipboardHistory.filter { it.id != id }
        status = null
    }

    fun stopCamera() = stopCameraSide()

    fun stopMicrophone() = stopMicrophoneSide()

    fun playFind(id: UUID) {
        if (id == selfId) return
        val packet = runCatching { client?.sealFind(true) }.getOrNull() ?: return
        radio?.ring(id, packet)
    }

    fun stopRemoteFind(id: UUID) {
        if (id == selfId) return
        val packet = runCatching { client?.sealFind(false) }.getOrNull() ?: return
        radio?.ring(id, packet)
    }

    fun stopLocalFind() {
        pendingFind = false
        tone.stop()
        findPlaying = false
    }

    override fun onCleared() {
        wantActive = false
        if (started) applyActive()
        radio?.stop()
        client?.close()
        multicast?.takeIf { it.isHeld }?.release()
        io.shutdownNow()
        super.onCleared()
    }

    private fun apply(event: NexusEvent) {
        when (event) {
            is NexusEvent.DeviceFound, is NexusEvent.DeviceLost, is NexusEvent.TrustChanged, is NexusEvent.PairingCompleted -> refresh()
            is NexusEvent.PairingRequested -> pairing = PairingPrompt(event.id, event.name, event.fingerprint)
            is NexusEvent.TransferRequested -> {
                val peer = devices.firstOrNull { it.id == event.device }?.name ?: "A computer"
                incoming = IncomingFile(event.device, event.transfer, peer, event.name.ifBlank { "a file" }, event.bytes)
            }
            is NexusEvent.TransferProgress -> {
                val peer = devices.firstOrNull { it.id == event.device }?.name ?: ""
                transfers = transfers + (event.transfer to TransferRow(event.transfer, peer, event.name, event.done, event.total, event.speed, "Transferring"))
            }
            is NexusEvent.TransferCompleted -> {
                val row = transfers[event.transfer]
                if (row != null) transfers = transfers + (event.transfer to row.copy(done = row.total, state = "Completed"))
                log("Transfer completed")
            }
            is NexusEvent.TransferFailed -> {
                val row = transfers[event.transfer]
                if (row != null) transfers = transfers + (event.transfer to row.copy(state = "Failed"))
                status = event.message
                log(event.message)
            }
            is NexusEvent.TransferCancelled -> {
                val row = transfers[event.transfer]
                if (row != null) transfers = transfers + (event.transfer to row.copy(state = "Cancelled"))
            }
            is NexusEvent.Clipboard -> {
                val clipboard = getApplication<Application>().getSystemService(ClipboardManager::class.java)
                clipboard?.setPrimaryClip(ClipData.newPlainText("Nexus", event.text))
                rememberText(event.text)
            }
            is NexusEvent.ClipboardImage -> rememberIncomingImage(event.path)
            is NexusEvent.DeviceStatusRequested -> replyStatus(event.device)
            is NexusEvent.DeviceStatus -> {
                val percent = if (event.percent < 0) -1 else event.percent
                details[event.device] = DeviceFacts(event.model, event.system, percent, event.state) to System.currentTimeMillis()
                detailTick++
            }
            is NexusEvent.Error -> {
                status = event.message
                log(event.message)
            }
            NexusEvent.Other -> Unit
        }
    }

    private fun applyMedia(event: NexusMedia) {
        when (event) {
            is NexusMedia.Opened -> beginPhoneMedia(event.video, event.audio, event.maxWidth, event.maxHeight, event.maxFps)
            NexusMedia.Stopped -> {
                releaseCaptures()
                cameraOn = false
                microphoneOn = false
                cameraConnected = false
                microphoneConnected = false
                if (cameraDetail == "Starting…" || cameraDetail == "Connected.") cameraDetail = "Not connected."
                if (audioDetail == "Starting…" || audioDetail == "Connected.") audioDetail = "Not connected."
            }
            NexusMedia.Other -> Unit
        }
    }

    private fun beginPhoneMedia(video: Boolean, audioWanted: Boolean, maxWidth: Int, maxHeight: Int, maxFps: Int) {
        releaseCaptures()
        expectVideo = video
        expectAudio = audioWanted
        pendingVideo = null
        pendingAudio = false
        val core = client
        if (video) {
            val capture = CameraCapture(
                getApplication(),
                send = { flags, timestamp, bytes -> runCatching { core?.sendMedia(true, flags, timestamp, bytes) } },
                ready = { width, height, fps ->
                    main.post {
                        pendingVideo = Triple(width, height, fps)
                        cameraOn = width > 0 && height > 0
                        cameraDetail = "Connected."
                        publishReady()
                    }
                },
                failed = { message -> main.post { stopPhoneMedia(message) } },
            )
            camera = capture
            cameraConnected = true
            cameraOn = false
            cameraDetail = "Starting…"
            capture.start(maxWidth, maxHeight, maxFps)
        }
        if (audioWanted) {
            val capture = AudioCapture(
                send = { timestamp, bytes -> runCatching { core?.sendMedia(false, 0, timestamp, bytes) } },
                ready = {
                    main.post {
                        pendingAudio = true
                        microphoneOn = true
                        audioDetail = "Connected."
                        publishReady()
                    }
                },
                failed = { message -> main.post { stopPhoneMedia(message) } },
            )
            audio = capture
            microphoneConnected = true
            microphoneOn = false
            audioDetail = "Starting…"
            capture.start()
        }
        updateSleep()
    }

    private fun publishReady() {
        if (expectVideo && pendingVideo == null) return
        if (expectAudio && !pendingAudio) return
        val video = pendingVideo ?: Triple(0, 0, 0)
        runCatching {
            client?.mediaReady(video.first, video.second, video.third, if (expectAudio) 48_000 else 0, if (expectAudio) 1 else 0)
        }
    }

    private fun stopCameraSide(detail: String = "Stopped.") {
        camera?.stop()
        camera = null
        cameraOn = false
        cameraConnected = false
        cameraDetail = detail
        expectVideo = false
        pendingVideo = null
        updateSleep()
        if (audio != null) publishReady() else client?.stopMedia()
    }

    private fun stopMicrophoneSide(detail: String = "Stopped.") {
        audio?.stop()
        audio = null
        microphoneOn = false
        microphoneConnected = false
        audioDetail = detail
        expectAudio = false
        pendingAudio = false
        updateSleep()
        if (camera != null) publishReady() else client?.stopMedia()
    }

    private fun stopPhoneMedia(detail: String = "Stopped.") {
        val live = camera != null || audio != null || cameraConnected || microphoneConnected
        releaseCaptures()
        cameraOn = false
        microphoneOn = false
        cameraConnected = false
        microphoneConnected = false
        if (!live) return
        if (expectVideo) cameraDetail = detail
        if (expectAudio) audioDetail = detail
        expectVideo = false
        expectAudio = false
        client?.stopMedia()
    }

    private fun releaseCaptures() {
        camera?.stop()
        audio?.stop()
        camera = null
        audio = null
        pendingVideo = null
        pendingAudio = false
        updateSleep()
    }

    private fun updateSleep() {
        keepAwake?.invoke(camera != null || audio != null)
    }

    private fun receiveFind(packet: ByteArray) {
        val play = runCatching { client?.openFind(packet) }.getOrNull() ?: return
        if (play) beginFind() else stopLocalFind()
    }

    private fun beginFind() {
        if (!active) {
            pendingFind = true
            tone.stop()
            findPlaying = false
            return
        }
        pendingFind = false
        findPlaying = tone.play()
    }

    private fun replyStatus(id: UUID) {
        val facts = phoneFacts(getApplication())
        runCatching { client?.replyStatus(id, facts.model, facts.system, facts.percent, facts.state) }
    }

    private fun requestDetails() {
        val core = client ?: return
        val now = System.currentTimeMillis()
        devices.filter { it.trust == TRUST_TRUSTED && it.online && it.id != selfId }.forEach { device ->
            val saved = details[device.id]
            if (saved == null || now - saved.second > 30_000) {
                runCatching { core.requestStatus(device.id) }
            }
        }
    }

    private fun sendUris(uris: List<Uri>, id: UUID) {
        val files = uris.mapNotNull { copyUri(it) }
        if (files.isEmpty()) {
            status = "That file could not be read."
            return
        }
        send(files, id)
    }

    private fun send(files: List<File>, id: UUID) {
        val device = devices.firstOrNull { it.id == id } ?: return
        if (!device.canSendFiles) {
            status = "That computer cannot receive files."
            return
        }
        val core = client ?: return
        status = null
        io.execute {
            files.forEach { file ->
                try {
                    try {
                        core.sendFile(id, file.absolutePath)
                    } catch (error: NexusException) {
                        if (!error.reconnect()) throw error
                        val peer = core.connectDevice(id)
                        core.sendFile(peer, file.absolutePath)
                    }
                } catch (error: NexusException) {
                    main.post { status = error.userMessage() }
                }
            }
        }
    }

    private fun sendClipboard(text: String) {
        if (text.encodeToByteArray().size > 200 * 1024 * 1024) {
            status = "That text is too long to sync."
            return
        }
        rememberText(text)
        status = null
        val targets = clipboardTargets()
        val core = client ?: return
        io.execute {
            targets.forEach { id ->
                try {
                    try {
                        core.sendClipboard(id, text)
                    } catch (error: NexusException) {
                        if (!error.reconnect()) throw error
                        core.sendClipboard(core.connectDevice(id), text)
                    }
                } catch (error: NexusException) {
                    main.post { status = error.userMessage() }
                }
            }
        }
    }

    private fun sendClipboardImage(bytes: ByteArray) {
        if (bytes.isEmpty() || bytes.size > 200 * 1024 * 1024) {
            status = "That photo is too large to sync."
            return
        }
        rememberImage(bytes)
        status = null
        val targets = clipboardTargets()
        val core = client ?: return
        io.execute {
            targets.forEach { id ->
                try {
                    try {
                        core.sendClipboardImage(id, bytes)
                    } catch (error: NexusException) {
                        if (!error.reconnect()) throw error
                        core.sendClipboardImage(core.connectDevice(id), bytes)
                    }
                } catch (error: NexusException) {
                    main.post { status = error.userMessage() }
                }
            }
        }
    }

    private fun clipboardTargets(): List<UUID> =
        devices.filter { it.trust == TRUST_TRUSTED && it.online && it.host.isNotEmpty() && it.port != 0 }.map { it.id }

    private fun clipboardUnavailable(): String {
        return if (devices.any { it.trust == TRUST_TRUSTED }) {
            "No trusted computer is on this network."
        } else {
            "Pair a computer in File transfer first."
        }
    }

    private fun rememberText(text: String) {
        val next = listOf(ClipboardItem(UUID.randomUUID(), text, null)) + clipboardHistory
        clipboardHistory = next.take(10)
    }

    private fun rememberImage(bytes: ByteArray) {
        val next = listOf(ClipboardItem(UUID.randomUUID(), null, bytes)) + clipboardHistory
        clipboardHistory = next.take(10)
    }

    private fun rememberIncomingImage(path: String) {
        val file = File(path)
        val bytes = runCatching { file.readBytes() }.getOrNull() ?: return
        file.delete()
        writeImage(bytes)
        rememberImage(bytes)
    }

    private fun writeImage(bytes: ByteArray) {
        val context = getApplication<Application>()
        val dir = File(context.cacheDir, "clipboard").apply { mkdirs() }
        val file = File(dir, "clip.jpg")
        file.writeBytes(bytes)
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        val clipboard = context.getSystemService(ClipboardManager::class.java)
        clipboard?.setPrimaryClip(ClipData.newUri(context.contentResolver, "Nexus", uri))
    }

    private fun copyUri(uri: Uri): File? {
        val context = getApplication<Application>()
        val name = displayName(uri) ?: "file"
        val dest = File(context.cacheDir, "send/$name").apply { parentFile?.mkdirs() }
        return try {
            context.contentResolver.openInputStream(uri)?.use { input ->
                dest.outputStream().use { input.copyTo(it) }
            } ?: return null
            dest
        } catch (_: Exception) {
            null
        }
    }

    private fun readUri(uri: Uri): ByteArray? {
        val context = getApplication<Application>()
        return context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
    }

    private fun displayName(uri: Uri): String? {
        val context = getApplication<Application>()
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0) return cursor.getString(index)
            }
        }
        return uri.lastPathSegment
    }

    private fun log(message: String) {
        logs = (logs + message).takeLast(200)
    }

    private fun phoneName(context: Context): String {
        return Settings.Global.getString(context.contentResolver, "device_name")
            ?: Settings.Secure.getString(context.contentResolver, "bluetooth_name")
            ?: android.os.Build.MODEL
            ?: "Nexus"
    }
}
