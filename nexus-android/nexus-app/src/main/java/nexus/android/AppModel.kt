package nexus.android

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import androidx.lifecycle.AndroidViewModel
import java.io.File
import java.net.URLConnection
import java.util.UUID
import java.util.concurrent.Executors
import nexus.android.approval.ApprovalDecision
import nexus.android.audio.AudioCapture
import nexus.android.camera.CameraCapture
import nexus.android.clipboard.ClipboardItem
import nexus.android.core.NEARBY_BLUETOOTH
import nexus.android.core.NexusClient
import nexus.android.core.NexusDevice
import nexus.android.core.NexusEvent
import nexus.android.core.NexusException
import nexus.android.core.NexusMedia
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TrustedDevice
import nexus.android.device.DeviceCard
import nexus.android.device.DeviceFacts
import nexus.android.device.phoneFacts
import nexus.android.files.TransferChime
import nexus.android.files.TransferRow
import nexus.android.find.BluetoothNearby
import nexus.android.find.FindPeer
import nexus.android.find.FindTone
import org.json.JSONArray
import org.json.JSONObject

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
    var confirming by mutableStateOf(false)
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
    var saveFolderLabel by mutableStateOf("")
    var keepAwake: ((Boolean) -> Unit)? = null

    var requestApproval: ((String) -> Unit)? = null
    private var client: NexusClient? = null
    private var radio: BluetoothNearby? = null
    private val tone = FindTone(getApplication())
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
    private val asked = HashMap<UUID, Long>()
    private var detailTick by mutableStateOf(0)
    private var shareFiles = listOf<File>()
    private var multicast: WifiManager.MulticastLock? = null
    private var treeUri: Uri? = null
    private val incomingTransfers = HashSet<UUID>()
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
    val nearby: List<NexusDevice>
        get() {
            val live = devices.filter { it.id != selfId && it.trust != TRUST_BLOCKED }
            val seen = live.map { it.id }.toSet()
            val offline = trusted.filter { it.trust == TRUST_TRUSTED && it.id != selfId && it.id !in seen }.map { record ->
                NexusDevice(
                    id = record.id,
                    name = record.name,
                    platform = record.platform,
                    host = "",
                    port = 0,
                    fingerprint = record.fingerprint,
                    capabilities = emptyList(),
                    trust = TRUST_TRUSTED,
                    online = false,
                    bluetooth = false,
                    lan = false,
                )
            }
            return live + offline
        }
    val findPeers: List<FindPeer>
        get() = devices.filter { it.trust == TRUST_TRUSTED && it.online && it.id != selfId }.map { FindPeer(it.id, it.name) }
    val deviceCards: List<DeviceCard>
        get() {
            detailTick
            val live = devices.filter { it.trust == TRUST_TRUSTED && it.id != selfId }
            val seen = live.map { it.id }.toSet()
            val rows = live.map { device -> cardFor(device.name, device.platform, device.online, device.capabilities, device.id) }.toMutableList()
            trusted.filter { it.trust == TRUST_TRUSTED && it.id != selfId && it.id !in seen }.forEach { record ->
                rows += cardFor(record.name, record.platform, false, emptyList(), record.id)
            }
            return rows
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
        loadDetails()
        loadSaveFolder()
        TransferChime.bind(context)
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

    fun chooseSaveFolder(uri: Uri) {
        val context = getApplication<Application>()
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        runCatching { context.contentResolver.takePersistableUriPermission(uri, flags) }
        context.getSharedPreferences("nexus", Context.MODE_PRIVATE).edit().putString("saveTree", uri.toString()).apply()
        treeUri = uri
        saveFolderLabel = folderLabel(uri)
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
        val launch = requestApproval
        if (launch == null) {
            status = ApprovalDecision.rejectedMessage
            return
        }
        confirming = true
        launch("Allow ${prompt.name} to pair with this phone.")
    }

    fun finishApproval(ok: Boolean, message: String?) {
        confirming = false
        val prompt = pairing
        if (message != null) status = message
        if (!ok || prompt == null) return
        runCatching { client?.decidePairing(prompt.id, true) }
        if (pairing?.id == prompt.id) pairing = null
        status = null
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
                incomingTransfers += event.transfer
                TransferChime.receiving()
                incoming = IncomingFile(event.device, event.transfer, peer, event.name.ifBlank { "a file" }, event.bytes)
            }
            is NexusEvent.TransferProgress -> {
                val existing = transfers[event.transfer]
                if (existing != null && existing.state != "Transferring") return
                val peer = devices.firstOrNull { it.id == event.device }?.name ?: ""
                transfers = transfers + (event.transfer to TransferRow(event.transfer, peer, event.name, event.done, event.total, event.speed, "Transferring"))
            }
            is NexusEvent.TransferCompleted -> {
                val incomingFile = incomingTransfers.remove(event.transfer)
                if (incomingFile) TransferChime.received() else TransferChime.sent()
                val row = transfers[event.transfer]
                if (row != null) {
                    transfers = transfers + (event.transfer to row.copy(done = row.total, state = "Completed"))
                    copyIntoFolder(row.file)
                }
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
                saveDetails()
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
            val shares = device.capabilities.isEmpty() || device.capabilities.contains("device-context")
            if (!shares) return@forEach
            val saved = details[device.id]
            val age = if (saved == null) Long.MAX_VALUE else now - saved.second
            val sinceAsk = now - (asked[device.id] ?: 0L)
            if ((saved == null || age >= 30_000) && sinceAsk >= 2_000) {
                asked[device.id] = now
                runCatching { core.requestStatus(device.id) }
            }
        }
    }

    private fun cardFor(name: String, platform: String, online: Boolean, capabilities: List<String>, id: UUID): DeviceCard {
        val saved = details[id]
        val shares = capabilities.isEmpty() || capabilities.contains("device-context") || saved != null
        return DeviceCard(name, platform, online, shares, saved?.first, saved?.second ?: 0L)
    }

    private fun detailsFile(): File = File(getApplication<Application>().filesDir, "Nexus/device-details.json")

    private fun loadDetails() {
        val file = detailsFile()
        if (!file.isFile) return
        runCatching {
            val array = JSONArray(file.readText())
            for (index in 0 until array.length()) {
                val item = array.getJSONObject(index)
                val id = UUID.fromString(item.getString("id"))
                val facts = DeviceFacts(item.getString("model"), item.getString("system"), item.getInt("percent"), item.getString("state"))
                details[id] = facts to item.getLong("updated")
            }
            detailTick++
        }
    }

    private fun saveDetails() {
        val array = JSONArray()
        details.forEach { (id, pair) ->
            array.put(
                JSONObject()
                    .put("id", id.toString())
                    .put("model", pair.first.model)
                    .put("system", pair.first.system)
                    .put("percent", pair.first.percent)
                    .put("state", pair.first.state)
                    .put("updated", pair.second),
            )
        }
        runCatching { detailsFile().apply { parentFile?.mkdirs() }.writeText(array.toString()) }
    }

    private fun loadSaveFolder() {
        val context = getApplication<Application>()
        val stored = context.getSharedPreferences("nexus", Context.MODE_PRIVATE).getString("saveTree", null)
        val uri = stored?.let { runCatching { Uri.parse(it) }.getOrNull() }
        if (uri != null && context.contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }) {
            treeUri = uri
            saveFolderLabel = folderLabel(uri)
        } else {
            saveFolderLabel = savePath
        }
    }

    private fun folderLabel(uri: Uri): String {
        val doc = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull() ?: return "Folder"
        return doc.substringAfter(':').substringAfterLast('/').ifBlank { "Folder" }
    }

    private fun copyIntoFolder(name: String) {
        val uri = treeUri ?: return
        val source = File(savePath, name)
        if (!source.isFile) return
        io.execute { runCatching { writeTree(uri, source) } }
    }

    private fun writeTree(uri: Uri, source: File) {
        val context = getApplication<Application>()
        val tree = DocumentFile.fromTreeUri(context, uri) ?: return
        val mime = URLConnection.guessContentTypeFromName(source.name) ?: "application/octet-stream"
        tree.findFile(source.name)?.delete()
        val dest = tree.createFile(mime, source.name) ?: return
        context.contentResolver.openOutputStream(dest.uri)?.use { output ->
            source.inputStream().use { input -> input.copyTo(output) }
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
        if (files.isEmpty()) return
        val core = client ?: return
        status = null
        TransferChime.sending()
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
