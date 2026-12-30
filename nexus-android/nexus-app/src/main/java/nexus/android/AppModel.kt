package nexus.android

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.ContentUris
import android.content.ContentValues
import android.media.MediaScannerConnection
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.DocumentsContract
import nexus.android.files.LogBook
import nexus.android.files.LogLine
import nexus.android.files.LogTag
import nexus.android.files.PromptLine
import nexus.android.files.SharedFiles
import nexus.android.files.SavedCopy
import nexus.android.files.platformLabel
import nexus.android.files.presentationPlatform
import nexus.android.files.SavedItem
import android.provider.MediaStore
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
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.jvm.Volatile
import nexus.android.approval.ApprovalDecision
import nexus.android.audio.AudioCapture
import nexus.android.camera.CameraCapture
import nexus.android.clipboard.ClipboardHistory
import nexus.android.clipboard.ClipboardItem
import nexus.android.core.ConnectionQuality
import nexus.android.core.L
import nexus.android.core.NEARBY_BLUETOOTH
import nexus.android.core.NexusClient
import nexus.android.core.NexusDevice
import nexus.android.core.NexusEvent
import nexus.android.core.NexusException
import nexus.android.core.NexusMedia
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TRUST_UNKNOWN
import nexus.android.display.DisplayComputer
import nexus.android.display.PhoneDisplay
import nexus.android.core.TrustedDevice
import nexus.android.device.DeviceCard
import nexus.android.device.DeviceFacts
import nexus.android.device.phoneFacts
import nexus.android.files.TransferChime
import nexus.android.files.TransferRow
import nexus.android.files.TransferHistory
import nexus.android.files.TransferRecord
import nexus.android.audio.MicLevel
import androidx.compose.runtime.mutableFloatStateOf
import nexus.android.find.BluetoothNearby
import nexus.android.notifications.NotificationBleServer
import nexus.android.find.FindPeer
import nexus.android.find.FindTone
import org.json.JSONArray
import org.json.JSONObject

class PairingPrompt(val id: UUID, val name: String, val fingerprint: String, val code: String = "")

/** This phone asked a device to pair. Its person compares code with the one on the other screen. */
class PairingCodeNotice(val id: UUID, val name: String, val code: String)

class IncomingFile(val device: UUID, val transfer: UUID, val peer: String, val name: String, val bytes: Long)

class AppModel(app: Application) : AndroidViewModel(app) {
    var area by mutableStateOf("Confirm devices")
        private set
    private val preferences = app.getSharedPreferences("nexus", Context.MODE_PRIVATE)
    private var tabletClient = preferences.getBoolean("tabletClient", false)
    internal fun enableTabletClient() {
        if (tabletClient) return
        tabletClient = true
        preferences.edit().putBoolean("tabletClient", true).apply()
        hub.tabletClient = true
        client?.let { core -> runCatching { core.setCapabilities(capabilityNames()) } }
    }

    private fun capabilityNames() = (listOf("file-transfer", "clipboard", "device-context", "battery", "find-device") +
        FeatureHub.capabilities + if (tabletClient) listOf("phone-client") else emptyList()).joinToString(",")

    internal var pageVisibility by mutableStateOf(PageVisibility(preferences.getStringSet("hiddenPages", null).orEmpty().toSet()))
        private set

    internal fun customize(visibility: PageVisibility) {
        pageVisibility = visibility
        preferences.edit().putStringSet("hiddenPages", visibility.hidden).apply()
        if (!visibility.allows(area)) {
            select(TabletSection.of(area).visiblePages(visibility).firstOrNull() ?: visibility.entry(Section.of(area)) ?: Section.Devices.area)
        }
    }
    /** The confirmed device whose own page is open, under the area "Device". */
    var openedDevice by mutableStateOf<UUID?>(null)
        private set
    /** Route and measured quality of the device page that is open. */
    var deviceQuality by mutableStateOf<ConnectionQuality?>(null)
        private set
    var qualityChecking by mutableStateOf(false)
        private set
    var qualityFailed by mutableStateOf(false)
        private set
    var trusting by mutableStateOf<UUID?>(null)
    var settingsOpen by mutableStateOf(false)
    /** The language in use (en or ru) and what was picked in Settings. The window keys on language. */
    var language by mutableStateOf(L.language)
        private set
    var languageChoice by mutableStateOf(L.choice)
        private set

    fun chooseLanguage(choice: String) {
        L.choose(getApplication(), choice)
        languageChoice = L.choice
        language = L.language
    }

    /** Keep the core, the network, and Bluetooth running while Nexus is off screen, behind a notification. */
    var background by mutableStateOf(
        app.getSharedPreferences("nexus", Context.MODE_PRIVATE).getBoolean(BACKGROUND_KEY, false),
    )
        private set
    var nameDraft by mutableStateOf("")
    var deviceName by mutableStateOf("Nexus")
    var devices by mutableStateOf(listOf<NexusDevice>())
    var trusted by mutableStateOf(listOf<TrustedDevice>())
    var logs by mutableStateOf(listOf<LogLine>())
    var selectedId by mutableStateOf<UUID?>(null)
    var mediaDevice by mutableStateOf<UUID?>(null)
    var transfers by mutableStateOf(mapOf<UUID, TransferRow>())
    /** Recent transfers, newest first: at most 25, kept between launches. */
    var recent by mutableStateOf(
        TransferHistory.decode(app.getSharedPreferences("nexus", Context.MODE_PRIVATE).getString(RECENT_KEY, null)),
    )
        private set
    /** How loud the microphone hears right now, 0 to 1, while a computer listens. */
    var micLevel by mutableFloatStateOf(0f)
        private set
    private var levelBlocks = 0
    private var statusText by mutableStateOf<String?>(null)
    /** The status line under the tabs. It goes away by itself after a few seconds, as on Mac and Windows. */
    var status: String?
        get() = statusText
        set(value) {
            statusText = value
            main.removeCallbacks(clearStatus)
            if (value != null) main.postDelayed(clearStatus, 6_000)
        }
    private val clearStatus = Runnable { statusText = null }
    private val directOnlyFlag = File(app.filesDir, "Nexus/direct-only")
    var directOnly by mutableStateOf(directOnlyFlag.isFile)
        private set
    var directOnlyError by mutableStateOf(false)
        private set

    fun chooseDirectOnly(enabled: Boolean) {
        directOnlyError = runCatching {
            if (enabled) {
                directOnlyFlag.createNewFile()
                directOnlyFlag.isFile
            } else {
                !directOnlyFlag.isFile || directOnlyFlag.delete()
            }
        }.getOrDefault(false).not()
        if (!directOnlyError) directOnly = enabled
    }

    var startupError by mutableStateOf<String?>(null)
    /** The pairing request on screen. Others wait in [pairings] until it is answered. */
    var pairing by mutableStateOf<PairingPrompt?>(null)
        private set
    private val pairings = PromptLine<UUID, PairingPrompt> { it.id }
    var pairingCode by mutableStateOf<PairingCodeNotice?>(null)
    private var approvalPrompt: PairingPrompt? = null
    var confirming by mutableStateOf(false)
    /** The incoming file on screen. A second offer waits in [offers] instead of taking its place. */
    var incoming by mutableStateOf<IncomingFile?>(null)
        private set
    private val offers = PromptLine<UUID, IncomingFile> { it.transfer }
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
    var bluetoothNote by mutableStateOf<String?>(null)
    var savePath by mutableStateOf("")
    var saveFolderLabel by mutableStateOf("")
    @Volatile private var sendToken = 0
    var keepAwake: ((Boolean) -> Unit)? = null

    var requestApproval: ((String) -> Unit)? = null
    private var client: NexusClient? = null
    var direct by mutableStateOf<nexus.android.direct.Direct?>(null)
        private set
    var pendingDirectPermission by mutableStateOf<UUID?>(null)
        private set
    private var afterDirectPermission: ((Boolean) -> Unit)? = null
    /** The computer the Display card is waiting for after asking for Nexus Direct. */
    var displayDirect by mutableStateOf<UUID?>(null)
        private set
    /** Why the last Display direct connection attempt stopped, or null. */
    var displayDirectMessage by mutableStateOf<String?>(null)
        private set
    private var displayDirectReady = false
    private var displayDirectStarted = false
    private var displayDirectOwned = false
    private var displayDirectVirtual = false
    private var displayDirectOnly: UUID? = null
    private val displayDirectTimeout = Runnable {
        if (displayDirect != null) {
            clearDisplayDirect(
                if (displayDirectReady) "Connected. Start screen sharing or Add Display on the computer."
                else "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.",
            )
        }
    }

    fun approveDirect() {
        val session = direct ?: return
        val request = session.consent ?: return
        if (pendingDirectPermission != null) return
        afterDirectPermission = { allowed ->
            if (direct === session && session.consent === request) {
                session.decide(allowed)
                if (!allowed) status = "Allow nearby Wi-Fi or location access for Nexus Direct."
            }
        }
        pendingDirectPermission = request.id
    }

    fun requestDirect(id: UUID) {
        val session = direct ?: return
        if (pendingDirectPermission != null) return
        afterDirectPermission = { allowed ->
            if (allowed) session.start(id)
            else session.stop("Allow nearby Wi-Fi or location access for Nexus Direct.")
        }
        pendingDirectPermission = id
    }

    fun directPermissionResult(allowed: Boolean) {
        val action = afterDirectPermission
        afterDirectPermission = null
        pendingDirectPermission = null
        action?.invoke(allowed)
    }

    /** Start Nexus Direct from a Display card and keep the wait tied to that computer and tab. */
    fun requestDisplayDirect(id: UUID, virtual: Boolean, only: UUID? = null) {
        val session = direct ?: return
        if (pendingDirectPermission != null || displayDirect != null) return
        val device = devices.firstOrNull { it.id == id }
        if (device == null || device.trust != TRUST_TRUSTED || !device.online || !device.bluetooth ||
            device.lan || device.direct || device.platform !in setOf("macos", "windows", "linux")) {
            displayDirectMessage = "The device is no longer available for Nexus Direct."
            return
        }
        displayDirect = id
        displayDirectReady = false
        displayDirectMessage = null
        displayDirectStarted = false
        displayDirectOwned = true
        displayDirectVirtual = virtual
        displayDirectOnly = only
        status = "Waiting for the other device to allow this connection."
        main.removeCallbacks(displayDirectTimeout)
        main.postDelayed(displayDirectTimeout, 140_000)
        afterDirectPermission = { allowed ->
            if (displayDirect == id && direct === session) {
                if (allowed) {
                    displayDirectStarted = true
                    session.forSend(id) { ready ->
                        if (displayDirect == id) {
                            if (ready) {
                                displayDirectReady = true
                                status = null
                                // The route is up; give the display probe one short window to hear the computer.
                                main.removeCallbacks(displayDirectTimeout)
                                main.postDelayed(displayDirectTimeout, 12_000)
                            } else {
                                clearDisplayDirect("Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")
                            }
                        }
                    }
                } else {
                    clearDisplayDirect("Allow nearby Wi-Fi or location access for Nexus Direct.")
                }
            }
        }
        pendingDirectPermission = id
    }

    fun cancelDisplayDirect(virtual: Boolean? = null, only: UUID? = null) {
        if (displayDirect == null) return
        if (virtual != null && (displayDirectVirtual != virtual || displayDirectOnly != only)) return
        if (pendingDirectPermission == displayDirect) afterDirectPermission = null
        clearDisplayDirect(null)
    }

    fun displayDirectUsed() {
        if (displayDirect == null) return
        main.removeCallbacks(displayDirectTimeout)
        displayDirect = null
        displayDirectReady = false
        displayDirectMessage = null
        displayDirectStarted = false
        displayDirectOwned = false
    }

    private fun clearDisplayDirect(message: String?) {
        val id = displayDirect
        main.removeCallbacks(displayDirectTimeout)
        displayDirect = null
        displayDirectReady = false
        displayDirectMessage = message
        val stop = displayDirectStarted && displayDirectOwned && id != null
        displayDirectStarted = false
        displayDirectOwned = false
        if (stop) direct?.stop()
    }
    private var radio: BluetoothNearby? = null
    private val tone = FindTone(getApplication())
    private var camera: CameraCapture? = null
    private var audio: AudioCapture? = null
    private var selfId: UUID? = null
    private var started = false
    private var active = false
    private var wantActive = false
    private var pendingFind = false
    private var radioHeld = false
    private val radioGraceMs = 5 * 60 * 1000L
    private val releaseRadioTask = Runnable { releaseHeldRadio() }
    var captureDevice by mutableStateOf<UUID?>(null)
        private set
    private var expectVideo = false
    private var expectAudio = false
    private var pendingVideo: Triple<Int, Int, Int>? = null
    private var pendingAudio = false
    /** Counts phone media starts, so a late answer from an older one is dropped. */
    private var mediaRun = 0
    /** Keeps the processor and Wi-Fi awake while the camera or the microphone goes to a computer off screen. */
    private var mediaWake: android.os.PowerManager.WakeLock? = null
    private var mediaWifi: WifiManager.WifiLock? = null
    private val details = HashMap<UUID, Pair<DeviceFacts, Long>>()
    private val asked = HashMap<UUID, Long>()
    private var detailTick by mutableStateOf(0)
    /** What another app shared, copied only when it is sent: a large video read on the main thread froze the window. */
    private var shareUris = listOf<Uri>()
    private var multicast: WifiManager.MulticastLock? = null
    private var treeUri: Uri? = null
    private val incomingTransfers = HashSet<UUID>()
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val watch = Executors.newSingleThreadExecutor()
    private val clipboardSaver = Executors.newSingleThreadExecutor()
    private val watchBusy = AtomicBoolean(false)
    private var refreshAfterWatch = false
    /** Feature messages: links, the remote, presence, photos, contacts, calendar, notifications, and sound. */
    val hub = FeatureHub(app, main, io)
    /** The phone's screen as one more monitor of a computer. */
    val display = PhoneDisplay()
    private var onlineTrusted = setOf<UUID>()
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
        get() = clipboardDevices().map { it.name }
    val localFacts: DeviceFacts get() = phoneFacts(getApplication())

    fun start() {
        if (started) return
        started = true
        val context = getApplication<Application>()
        val configuration = context.resources.configuration
        if (tabletWindow(configuration.screenWidthDp, configuration.screenHeightDp,
                context.packageManager.hasSystemFeature("android.hardware.sensor.hinge_angle"))) enableTabletClient()
        val data = File(context.filesDir, "Nexus").apply { mkdirs() }
        val save = File(context.filesDir, "Downloads").apply { mkdirs() }
        savePath = save.absolutePath
        // Copies of sent files left by a send that the system stopped halfway.
        io.execute { File(context.cacheDir, "send").deleteRecursively() }
        loadDetails()
        loadSaveFolder()
        clipboardHistory = ClipboardHistory.load(clipboardFolder())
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
            hub.tabletClient = tabletClient
            core.setCapabilities(capabilityNames())
            core.start()
            client = core
            hub.client = core
            display.key = { id, context -> client?.udpKey(id, context) }
            display.presence = { client?.presenceId() }
            display.resolve = { id -> client?.resolvePresence(id) ?: id }
            hub.devices = { devices }
            hub.isActive = { active }
            hub.report = { status = it }
            hub.trouble = { log(it, LogTag.FEATURE) }
            hub.foregroundChanged = { refreshForeground() }
            hub.start()
            val identity = core.identity()
            selfId = identity.id
            deviceName = identity.name
            nameDraft = identity.name
            val nearby = BluetoothNearby(context)
            val session = nexus.android.direct.Direct(context, core,
                { updateWouldInterrupt() || display.showing != null || hub.phoneSending }, nearby::deviceForDirect)
            direct = session
            session.onPaired = { peer ->
                main.post {
                    if (trusting == peer) {
                        trusting = null
                        status = null
                    }
                    refresh()
                }
            }
            nearby.directRead = session::read
            nearby.directWrite = session::write
            nearby.directDisconnected = session::disconnected
            nearby.onFind = { receiveFind(it) }
            nearby.onStatus = { log(it, LogTag.BLUETOOTH) }
            nearby.onBlocked = { bluetoothNote = it }
            nearby.onNearby = { sighting ->
                runCatching {
                    core.noteNearby(
                        sighting.id,
                        sighting.name.ifEmpty { core.trusted().firstOrNull { it.id == sighting.id }?.name.orEmpty() },
                        sighting.platform,
                        "",
                        sighting.hosts,
                        sighting.listenPort,
                        NEARBY_BLUETOOTH,
                    )
                }
            }
            nearby.presence = { core.presenceId() }
            nearby.resolve = { core.resolvePresence(it) }
            val notifications = NotificationBleServer().apply {
                resolve = { core.resolvePresence(it) }
                key = { id, context -> runCatching { core.udpKey(id, context) }.getOrNull() }
                enabled = { hub.shareNotifications }
                quietState = hub::quietForBluetooth
                receiveQuiet = hub::receiveQuietBluetooth
                onQuietMissing = nearby::refreshForQuietSubscriber
                transmit = nearby::sendNotification
                disconnect = nearby::disconnectNotification
            }
            nearby.onNotificationLink = notifications::subscribed
            nearby.onNotificationWrite = notifications::write
            nearby.onNotificationSent = notifications::sent
            nearby.onNotificationMtu = notifications::mtu
            nearby.onNotificationReset = notifications::reset
            hub.publishNotificationBle = notifications::publish
            hub.publishQuietBle = notifications::quietChanged
            hub.stopNotificationBle = notifications::sharingDisabled
            nearby.start(identity.name, core.port())
            radio = nearby
            refresh()
            applyActive()
            publishStaged()
        } catch (error: Throwable) {
            startupError = when (error) {
                is NexusException -> error.userMessage()
                is UnsatisfiedLinkError -> "The Nexus core library is missing. Install Rust and the Android NDK, then rebuild."
                else -> error.message ?: "Nexus could not start."
            }
        }
    }

    fun setActive(value: Boolean) {
        if (!value) hub.closeTrackpad()
        wantActive = value
        if (started) applyActive()
    }

    private fun applyActive() {
        val next = wantActive
        if (active == next) return
        active = next
        // Off screen the phone shows no picture: the computer removes its monitor at once.
        if (!next) display.disconnect()
        if (next) {
            main.removeCallbacks(releaseRadioTask)
            radioHeld = false
            radio?.setBackground(false)
            radio?.resume()
            main.removeCallbacks(poll)
            main.post(poll)
            refresh()
            if (pendingFind) beginFind()
            refreshForeground()
        } else {
            main.removeCallbacks(poll)
            if (background) keepRunning() else holdRadio()
        }
        hub.presenceChanged()
    }

    /** Off screen with background work on: the radio saves the battery and the notification keeps Nexus alive. */
    private fun keepRunning() {
        if (PhoneShutdown.inProcess) return
        main.removeCallbacks(releaseRadioTask)
        radioHeld = true
        radio?.setBackground(true)
        radio?.resume()
        refreshForeground()
    }

    fun changeBackground(on: Boolean) {
        background = on
        getApplication<Application>().getSharedPreferences("nexus", Context.MODE_PRIVATE).edit().putBoolean(BACKGROUND_KEY, on).apply()
        if (active || !started) return
        if (on) keepRunning() else holdRadio()
    }

    /** Started by the system without the window: after a reboot, or when the service was brought back. */
    fun startInBackground() {
        if (PhoneShutdown.leaving(getApplication(), null)) return
        start()
        if (!active) applyActive()
        if (!active && background) keepRunning()
    }

    /** The Send clipboard action in the notification. A short invisible window reads the clipboard for it. */
    fun sendClipboardFromNotification(): String {
        status = null
        pasteClipboard()
        return status ?: "Clipboard sent"
    }

    private fun holdRadio() {
        if (PhoneShutdown.inProcess) return
        radioHeld = true
        // Off screen Android drops a scan without a filter once the screen goes dark: computers vanished.
        radio?.setBackground(true)
        radio?.resume()
        NexusForeground.show(getApplication(), camera = camera != null, nearby = true, microphone = audio != null) {}
        main.removeCallbacks(releaseRadioTask)
        main.postDelayed(releaseRadioTask, radioGraceMs)
    }

    private fun releaseHeldRadio() {
        if (background && !active) return
        // A ringing phone or a running transfer keeps the notification: without it Android may freeze Nexus
        // off screen, and a large file would stop halfway.
        if (tone.isPlaying() || transferring()) {
            main.postDelayed(releaseRadioTask, 25_000)
            return
        }
        radio?.pause()
        radioHeld = false
        refreshForeground()
    }

    private fun transferring(): Boolean = transfers.values.any { it.state == "Transferring" } || incoming != null

    /** Update restarts Nexus: a transfer, the camera, the microphone, or the computer's sound would stop. */
    fun updateWouldInterrupt(): Boolean = transferring() || cameraOn || microphoneOn || hub.soundPlaying

    private fun refreshForeground() {
        val context = getApplication<Application>()
        if (PhoneShutdown.inProcess) {
            NexusForeground.hide(context)
            return
        }
        val playback = hub.soundPlaying
        val projection = hub.phoneSending
        when {
            // With background work on, the service runs while Nexus is on screen too: only then may it take the
            // camera and the microphone, which a computer opens later with Nexus off screen or swiped away.
            camera != null || audio != null || radioHeld || playback || projection || (active && background) ->
                NexusForeground.show(
                    context,
                    camera = camera != null,
                    nearby = radioHeld,
                    projection = projection,
                    playback = playback,
                    microphone = audio != null,
                    standby = active,
                ) {}
            else -> NexusForeground.hide(context)
        }
    }

    fun refresh() {
        val core = client ?: return
        if (!watchBusy.compareAndSet(false, true)) {
            refreshAfterWatch = true
            return
        }
        val details = area in detailAreas
        val opened = openedDevice
        watch.execute {
            val found = runCatching { core.devices() }.getOrNull()
            val known = runCatching { core.trusted() }.getOrNull()
            val quality = opened?.let { runCatching { core.quality(it) }.getOrNull() }
            main.post {
                watchBusy.set(false)
                if (openedDevice == opened) deviceQuality = quality
                if (found != null) {
                    logDevices(devices, found)
                    devices = found
                    if (trusting == null && client === core && found.any { it.bluetooth && it.trust == TRUST_UNKNOWN }) {
                        direct?.refreshPresence()
                    }
                    greetNewcomers(found)
                    display.setComputers(
                        found.filter { it.trust == TRUST_TRUSTED && it.online && it.platform.lowercase() in setOf("macos", "windows", "linux") }
                            .map { DisplayComputer(it.id, it.name, it.host, if (it.direct) direct?.networkFor(it.id) else null) },
                    )
                }
                if (known != null) trusted = known
                if (details) requestDetails()
                if (refreshAfterWatch) {
                    refreshAfterWatch = false
                    refresh()
                }
            }
        }
    }

    fun select(area: String, fromDevice: UUID? = null) {
        if (!pageVisibility.allows(area)) return
        if (fromDevice != null) {
            when (area) {
                Section.Share.area -> selectedId = fromDevice
                Section.Remote.area -> hub.remoteSelection = fromDevice
            }
            if (TabletSection.of(area) == TabletSection.Phone) hub.phoneWorkspace.phone = fromDevice
        }
        if (Section.of(area) == Section.Media && (fromDevice != null || Section.of(this.area) != Section.Media)) {
            mediaDevice = fromDevice
        }
        this.area = area
        if (area in detailAreas) requestDetails()
        if (area == "Device control") hub.refreshRemote()
    }

    /** A trusted computer that just came online hears where this phone is. */
    private fun greetNewcomers(found: List<NexusDevice>) {
        val now = found.filter { it.trust == TRUST_TRUSTED && it.online && it.id != selfId }.map { it.id }.toSet()
        (now - onlineTrusted).forEach { hub.greet(it) }
        onlineTrusted = now
    }

    /** Text or a link another app shared to Nexus goes to the Links page. */
    fun receiveText(text: String) {
        hub.handoffDraft = text.trim()
        select("Activity handoff")
    }

    fun trust(id: UUID) {
        if (trusting != null) return
        val core = client ?: return
        trusting = id
        status = "Waiting for the other device to allow this connection."
        val device = devices.firstOrNull { it.id == id }
        val bleOnly = device != null && device.trust == TRUST_UNKNOWN && device.online && device.bluetooth &&
            !device.lan && device.host.isEmpty()
        if (bleOnly) {
            val session = direct
            if (session == null) {
                trusting = null
                status = "The device could not be confirmed."
                return
            }
            session.pair(id) { ok ->
                main.post {
                    if (trusting == id) trusting = null
                    if (ok) {
                        status = null
                        refresh()
                    } else {
                        status = "The device could not be confirmed."
                        log("Pairing failed", LogTag.ERROR)
                    }
                }
            }
            return
        }
        io.execute {
            try {
                core.connectDevice(id)
                main.post {
                    trusting = null
                    status = null
                    refresh()
                }
            } catch (error: NexusException) {
                main.post {
                    trusting = null
                    status = error.userMessage()
                    log("Pairing failed: ${error.userMessage()}", LogTag.ERROR)
                }
            }
        }
    }

    fun chooseSaveFolder(uri: Uri) {
        if (privateAppTree(uri) || plainDownloads(uri)) {
            treeUri = null
            getApplication<Application>().getSharedPreferences("nexus", Context.MODE_PRIVATE).edit().remove("saveTree").apply()
            saveFolderLabel = "Downloads/Nexus"
            return
        }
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
        approvalPrompt = prompt
        confirming = true
        // The system confirmation draws this as it is, so it goes in the window's language.
        launch(L.f("Allow %@ to pair with this phone.", prompt.name))
    }

    fun finishApproval(ok: Boolean, message: String?) {
        confirming = false
        val prompt = approvalPrompt
        approvalPrompt = null
        if (message != null) status = message
        if (!ok || prompt == null || pairing !== prompt) return
        val core = client ?: return
        val decision = runCatching { core.decidePairing(prompt.id, true) }
        if (decision.isFailure) {
            dropPairing(prompt.id)
            refresh()
            return
        }
        log("Allowed ${prompt.name} to pair", LogTag.PAIRING)
        dropPairing(prompt.id)
        status = null
    }

    /** Stops showing the code here. The other device still decides. */
    fun closePairingCode() {
        pairingCode = null
    }

    fun rejectPairing() {
        val prompt = pairing ?: return
        runCatching { client?.decidePairing(prompt.id, false) }
        log("Declined pairing with ${prompt.name}", LogTag.PAIRING)
        dropPairing(prompt.id)
    }

    private fun clearPairing(id: UUID) {
        if (pairingCode?.id == id) pairingCode = null
        dropPairing(id)
    }

    private fun dropPairing(id: UUID) {
        pairings.drop(id)
        pairing = pairings.shown
    }

    fun acceptIncoming() {
        val offer = incoming ?: return
        runCatching { client?.decideTransfer(offer.transfer, true) }
        log("Accepted ${offer.name} from ${offer.peer}", LogTag.TRANSFER)
        // The row shows from the start: an empty file or a folder of empty folders sends no progress at all.
        if (transfers[offer.transfer] == null) {
            transfers = transfers + (offer.transfer to TransferRow(offer.transfer, offer.peer, offer.name, 0, offer.bytes, 0, "Transferring"))
        }
        dropOffer(offer.transfer)
    }

    fun declineIncoming() {
        val offer = incoming ?: return
        runCatching { client?.decideTransfer(offer.transfer, false) }
        log("Declined ${offer.name} from ${offer.peer}", LogTag.TRANSFER)
        incomingTransfers.remove(offer.transfer)
        dropOffer(offer.transfer)
    }

    private fun dropOffer(id: UUID) {
        offers.drop(id)
        incoming = offers.shown
    }

    fun sendPicked(uris: List<Uri>) {
        if (uris.isEmpty()) return
        val id = selectedId
        if (id == null) {
            status = "Choose a computer first."
            return
        }
        sendUris(uris, id)
    }

    internal fun sendDropped(uris: List<Uri>, id: UUID, onCopied: () -> Unit) {
        if (devices.none { it.id == id && it.trust == TRUST_TRUSTED && it.canSendFiles }) {
            onCopied()
            return
        }
        sendUris(uris.filter { SharedFiles.accepts(it.scheme) }, id, onCopied)
    }

    fun receiveShare(shared: List<Uri>) {
        val uris = shared.filter { SharedFiles.accepts(it.scheme) }
        if (uris.size < shared.size) status = "Nexus sends only files that other apps share with it."
        if (uris.isEmpty()) return
        shareUris = uris
        shareOpen = true
    }

    fun sendShared(id: UUID) {
        shareOpen = false
        sendUris(shareUris, id)
        shareUris = emptyList()
    }

    fun dismissShare() {
        shareOpen = false
        shareUris = emptyList()
    }

    fun cancel(id: UUID) {
        sendToken++
        client?.cancelTransfer(id)
        val row = transfers[id]
        if (row != null && row.state == "Transferring") {
            transfers = transfers + (id to row.copy(state = "Cancelled"))
        }
    }

    fun dismiss(id: UUID) {
        transfers = transfers - id
    }

    /** Opens a confirmed device's own page: its details, Find, Remove, and Block. */
    fun openDevice(id: UUID) {
        if (openedDevice != id) {
            deviceQuality = null
            qualityChecking = false
            qualityFailed = false
        }
        openedDevice = id
        select("Device")
        refresh()
    }

    /** Connects if needed and pings this device for the quality line. Runs off the UI thread. */
    fun checkQuality() {
        val core = client ?: return
        val id = openedDevice ?: return
        if (qualityChecking) return
        qualityChecking = true
        qualityFailed = false
        Thread({
            val result = runCatching { core.measureQuality(id) }
            main.post {
                if (openedDevice != id) return@post
                qualityChecking = false
                val quality = result.getOrNull()
                if (quality != null) {
                    deviceQuality = quality
                    qualityFailed = false
                } else {
                    qualityFailed = true
                }
            }
        }, "nexus-quality").apply { isDaemon = true }.start()
    }

    /** What the device page shows: the saved details, or why there are none. */
    fun deviceCard(id: UUID): DeviceCard? {
        detailTick
        val live = devices.firstOrNull { it.id == id }
        if (live != null) return cardFor(live.name, live.platform, live.online, live.capabilities, id)
        val record = trusted.firstOrNull { it.id == id } ?: return null
        return cardFor(record.name, record.platform, false, emptyList(), id)
    }

    fun removeTrust(id: UUID) {
        log("Removed ${nameOf(id)}", LogTag.PAIRING)
        client?.let { core -> runCatching { core.removeTrust(id) }.onSuccess { hub.resetPermissions(id) } }
        refresh()
    }

    fun block(id: UUID) {
        log("Blocked ${nameOf(id)}", LogTag.PAIRING)
        client?.let { core -> runCatching { core.block(id) }.onSuccess { hub.resetPermissions(id) } }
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
        if (clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) {
            status = "Private clipboard content is not shared."
            return
        }
        val item = clip.getItemAt(0)
        val uri = item.uri
        if (uri != null && clip.description?.hasMimeType("text/plain") != true) {
            val bytes = runCatching { readUri(uri) }.getOrNull()
            val mime = runCatching { getApplication<Application>().contentResolver.getType(uri) }.getOrNull()
            when {
                bytes == null -> status = "Copy text or a photo first, then paste."
                // A copied file is not a photo. Files go from the Files part of this tab.
                !nexus.android.clipboard.isPhoto(mime, bytes.copyOf(minOf(bytes.size, 12))) -> status = "The clipboard holds a file. Send files from Files."
                else -> sendClipboardImage(bytes)
            }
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
        keepClipboard(listOf(item) + clipboardHistory.filter { it.id != id })
        status = null
        if (!clipboardEnabled) return
        if (clipboardTargets().isEmpty()) {
            status = clipboardUnavailable()
            return
        }
        if (image != null) sendClipboardImage(image, remember = false)
        else if (!text.isNullOrEmpty()) sendClipboard(text, remember = false)
    }

    fun deleteClipboardItem(id: UUID) = keepClipboard(clipboardHistory.filter { it.id != id })

    fun clearClipboardHistory() = keepClipboard(emptyList())

    fun stopCamera() = stopCameraSide()

    fun stopMicrophone() = stopMicrophoneSide()

    /**
     * Devices this phone rang in the last 20 seconds; their Find button shows Stop. A stop that comes back from one
     * of them means its sound was stopped over there, so the button goes back to Play sound.
     */
    var findsOut by mutableStateOf(emptySet<UUID>())
        private set
    private val findsOutStarted = HashMap<UUID, Long>()

    /** The device that started the sound playing on this phone now. Stop here sends the stop back to it. */
    private var findRinger: UUID? = null

    fun playFind(id: UUID) {
        if (id == selfId) return
        val packet = runCatching { client?.sealFind(true) }.getOrNull() ?: return
        val started = SystemClock.elapsedRealtime()
        findsOut = findsOut + id
        findsOutStarted[id] = started
        ringEverywhere(id, packet)
        // The other device stops by itself after 20 seconds; the button goes back then too.
        main.postDelayed({
            if (findsOutStarted[id] == started) {
                findsOutStarted.remove(id)
                findsOut = findsOut - id
            }
        }, 20_000)
    }

    fun stopRemoteFind(id: UUID) {
        findsOutStarted.remove(id)
        findsOut = findsOut - id
        sendFindStop(id)
    }

    private fun sendFindStop(id: UUID) {
        if (id == selfId) return
        val packet = runCatching { client?.sealFind(false) }.getOrNull() ?: return
        ringEverywhere(id, packet)
    }

    /** The same signed packet goes over Bluetooth and over the LAN. The first one to arrive starts the sound, the other is dropped as a repeat. */
    private fun ringEverywhere(id: UUID, packet: ByteArray) {
        radio?.ring(id, packet)
        val core = client ?: return
        io.execute { runCatching { core.sendFind(id, packet) } }
    }

    /** Stop on this phone: ends the sound and tells the device that rang, so its button goes back to Find. */
    fun stopLocalFind() {
        endFindHere()
        findRinger?.let {
            findRinger = null
            sendFindStop(it)
        }
    }

    private fun endFindHere() {
        pendingFind = false
        tone.stop()
        findPlaying = false
    }

    /**
     * The phone is turning off. Drop the notification first so nothing asks to come back, then let go of
     * Bluetooth, the camera, the sound, and the Wi-Fi lock. The core closes its sockets off the main thread.
     */
    fun releaseForShutdown() {
        directPermissionResult(false)
        cancelDisplayDirect()
        wantActive = false
        active = false
        main.removeCallbacks(poll)
        main.removeCallbacks(releaseRadioTask)
        radioHeld = false
        NexusForeground.hide(getApplication())
        runCatching { camera?.stop() }
        camera = null
        runCatching { radio?.stop() }
        holdMediaLocks(false)
        runCatching { hub.stop() }
        multicast?.takeIf { it.isHeld }?.release()
        val core = client ?: return
        client = null
        hub.client = null
        direct?.let { it.close(); direct = null; return }
        Thread({ runCatching { core.close() } }, "nexus-shutdown").apply { isDaemon = true }.start()
    }

    override fun onCleared() {
        directPermissionResult(false)
        cancelDisplayDirect()
        sendToken++
        wantActive = false
        active = false
        main.removeCallbacks(releaseRadioTask)
        radioHeld = false
        NexusForeground.hide(getApplication())
        radio?.stop()
        hub.stop()
        holdMediaLocks(false)
        direct?.close() ?: client?.close()
        multicast?.takeIf { it.isHeld }?.release()
        io.shutdownNow()
        super.onCleared()
    }

    /** The sender withdrew an offer still waiting for an answer, or it failed: its prompt goes away. */
    private fun withdrawOffer(id: UUID) {
        if (!offers.holds(id)) return
        incomingTransfers.remove(id)
        dropOffer(id)
    }

    private fun apply(event: NexusEvent) {
        when (event) {
            is NexusEvent.DeviceFound, is NexusEvent.DeviceLost -> refresh()
            is NexusEvent.TrustChanged -> {
                if (event.message == "removed") clearPairing(event.id)
                refresh()
            }
            is NexusEvent.PairingCompleted -> {
                clearPairing(event.id)
                refresh()
            }
            is NexusEvent.PairingRequested -> {
                pairings.add(PairingPrompt(event.id, event.name, event.fingerprint, event.code))
                pairing = pairings.shown
                log("${event.name} wants to connect", LogTag.PAIRING)
            }
            is NexusEvent.PairingCode -> {
                pairingCode = PairingCodeNotice(event.id, event.name, event.code)
                log("Waiting for ${event.name} to allow, code ${event.code}", LogTag.PAIRING)
            }
            is NexusEvent.PairingRejected -> {
                if (pairingCode?.id == event.id) pairingCode = null
                // The one being confirmed stays until the confirmation ends; one still waiting just leaves.
                if (!(confirming && pairing?.id == event.id)) dropPairing(event.id)
            }
            is NexusEvent.TransferRequested -> {
                val peer = knownName(event.device) ?: event.peerName.ifBlank { "A device" }
                incomingTransfers += event.transfer
                TransferChime.receiving()
                offers.add(IncomingFile(event.device, event.transfer, peer, event.name.ifBlank { "a file" }, event.bytes))
                incoming = offers.shown
                log("Incoming file from $peer", LogTag.TRANSFER)
            }
            is NexusEvent.TransferProgress -> {
                val existing = transfers[event.transfer]
                if (existing != null && existing.state != "Transferring") return
                val peer = knownName(event.device) ?: existing?.peer ?: ""
                val name = event.name.ifBlank { existing?.file ?: "File" }
                val total = if (event.total > 0) event.total else existing?.total ?: 0
                val done = maxOf(event.done, existing?.done ?: 0L)
                if (existing != null && existing.done == done && existing.total == total && existing.file == name) return
                transfers = transfers + (event.transfer to TransferRow(event.transfer, peer, name, done, total, event.speed, "Transferring"))
            }
            is NexusEvent.TransferCompleted -> {
                // A trusted device sends without asking, so no question marked it incoming: saved paths do, as on the iPhone.
                val incomingFile = incomingTransfers.remove(event.transfer) || event.paths.isNotEmpty()
                if (incomingFile) TransferChime.received() else TransferChime.sent()
                val row = transfers[event.transfer]
                if (row != null) {
                    transfers = transfers + (event.transfer to row.copy(done = row.total, state = "Completed"))
                    // A trusted device sends without asking, so only the saved paths tell a received transfer.
                    rememberTransfer(row, incomingFile)
                }
                // A sent transfer has no saved paths: there is nothing to copy. A received one is copied even
                // without a row, or its files stayed in Nexus's own folder where nothing can open them.
                if (event.paths.isNotEmpty()) copyIntoFolder(event.transfer, event.paths.map(::File))
                val finished = row?.file ?: "file"
                log("Transfer completed: $finished", LogTag.TRANSFER)
            }
            is NexusEvent.TransferFailed -> {
                withdrawOffer(event.transfer)
                val row = transfers[event.transfer]
                if (row != null) transfers = transfers + (event.transfer to row.copy(state = "Failed"))
                status = event.message
                log(event.message, LogTag.ERROR)
            }
            is NexusEvent.TransferCancelled -> {
                withdrawOffer(event.transfer)
                val row = transfers[event.transfer]
                if (row != null) transfers = transfers + (event.transfer to row.copy(state = "Cancelled"))
                val stopped = row?.file ?: "file"
                log("Transfer cancelled: $stopped", LogTag.TRANSFER)
            }
            is NexusEvent.Clipboard -> {
                if (!hub.allows(FeatureHub.DevicePermission.Clipboard, event.device)) return
                log("Clipboard from ${nameOf(event.device)}", LogTag.FEATURE)
                val clipboard = getApplication<Application>().getSystemService(ClipboardManager::class.java)
                clipboard?.setPrimaryClip(ClipData.newPlainText("Nexus", event.text))
                rememberText(event.text, knownName(event.device) ?: L.t("Device"))
            }
            is NexusEvent.ClipboardImage -> rememberIncomingImage(event.device, event.path)
            is NexusEvent.Find -> {
                log("Find device signal", LogTag.FEATURE)
                receiveFind(event.packet)
            }
            is NexusEvent.DeviceStatusRequested -> replyStatus(event.device)
            is NexusEvent.DeviceStatus -> {
                val percent = if (event.percent < 0) -1 else event.percent
                details[event.device] = DeviceFacts(event.model, event.system, percent, event.state) to System.currentTimeMillis()
                detailTick++
                saveDetails()
            }
            is NexusEvent.Feature -> hub.receive(event.device, event.feature, event.json)
            is NexusEvent.Error -> {
                status = event.message
                log(event.message, LogTag.ERROR)
            }
            NexusEvent.Other -> Unit
        }
    }

    private fun applyMedia(event: NexusMedia) {
        when (event) {
            is NexusMedia.Opened -> {
                captureDevice = event.device
                beginPhoneMedia(event.video, event.audio, event.maxWidth, event.maxHeight, event.maxFps)
            }
            NexusMedia.Stopped -> {
                captureDevice = null
                releaseCaptures()
                cameraOn = false
                microphoneOn = false
                cameraConnected = false
                microphoneConnected = false
                if (cameraDetail == "Starting…" || cameraDetail == "Connected.") cameraDetail = "Not connected."
                if (audioDetail == "Starting…" || audioDetail == "Connected.") audioDetail = "Not connected."
            }
            NexusMedia.KeyframeWanted -> camera?.requestKeyframe()
            is NexusMedia.StreamOpened -> hub.soundOpened(event.device, event.sampleRate, event.channels)
            is NexusMedia.StreamAudio -> Unit
            is NexusMedia.StreamStopped -> hub.soundStopped(event.reason)
            NexusMedia.Other -> Unit
        }
    }

    private fun beginPhoneMedia(video: Boolean, audioWanted: Boolean, maxWidth: Int, maxHeight: Int, maxFps: Int) {
        releaseCaptures(refresh = false)
        when {
            video && audioWanted -> log("A computer asked for the camera and the microphone", LogTag.FEATURE)
            video -> log("A computer asked for the camera", LogTag.FEATURE)
            audioWanted -> log("A computer asked for the microphone", LogTag.FEATURE)
        }
        expectVideo = video
        expectAudio = audioWanted
        cameraOn = false
        microphoneOn = false
        cameraConnected = video
        microphoneConnected = audioWanted
        cameraDetail = if (video) "Starting…" else "Not connected."
        audioDetail = if (audioWanted) "Starting…" else "Not connected."
        val core = client
        val run = ++mediaRun
        var cameraCapture: CameraCapture? = null
        var audioCapture: AudioCapture? = null
        if (video) {
            cameraCapture = CameraCapture(
                getApplication(),
                send = { flags, timestamp, bytes -> runCatching { core?.sendMedia(true, flags, timestamp, bytes) } },
                ready = { width, height, fps ->
                    main.post {
                        if (run != mediaRun) return@post
                        pendingVideo = Triple(width, height, fps)
                        cameraOn = width > 0 && height > 0
                        cameraDetail = "Connected."
                        publishReady()
                    }
                },
                failed = { message -> main.post { if (run == mediaRun) stopPhoneMedia(message) } },
            )
            camera = cameraCapture
        }
        if (audioWanted) {
            audioCapture = AudioCapture(
                send = { timestamp, bytes ->
                    runCatching { core?.sendMedia(false, 0, timestamp, bytes) }
                    // Five 20 ms blocks a reading: the bar moves ten times a second without redrawing on every block.
                    if (++levelBlocks % 5 == 0) {
                        val level = MicLevel.of(bytes)
                        main.post { if (run == mediaRun) micLevel = level }
                    }
                },
                ready = {
                    main.post {
                        if (run != mediaRun) return@post
                        pendingAudio = true
                        microphoneOn = true
                        audioDetail = "Connected."
                        publishReady()
                    }
                },
                failed = { message -> main.post { if (run == mediaRun) stopPhoneMedia(message) } },
            )
            audio = audioCapture
        }
        updateSleep()
        if (!video && !audioWanted) {
            refreshForeground()
            return
        }
        // The capture starts only once the service has the camera or the microphone type. Without it Android
        // refuses the camera off screen and hands the microphone only silence, which the computer took for sound.
        NexusForeground.show(
            getApplication(),
            camera = video,
            nearby = radioHeld,
            projection = hub.phoneSending,
            playback = hub.soundPlaying,
            microphone = audioWanted,
            standby = active,
        ) { ok ->
            main.post {
                if (run != mediaRun) return@post
                val refusal = mediaRefusal(ok, video, audioWanted)
                if (refusal != null) {
                    stopPhoneMedia(refusal)
                    return@post
                }
                // A side the computer stopped while the service was starting stays stopped.
                if (camera === cameraCapture) cameraCapture?.start(maxWidth, maxHeight, maxFps)
                if (audio === audioCapture) audioCapture?.start()
            }
        }
    }

    /** Why the camera or the microphone cannot start, or null when the service has what they need. */
    private fun mediaRefusal(ok: Boolean, video: Boolean, audioWanted: Boolean): String? {
        val context = getApplication<Application>()
        fun missing(name: String) = context.checkSelfPermission(name) != android.content.pm.PackageManager.PERMISSION_GRANTED
        if (video && missing(android.Manifest.permission.CAMERA)) return "Camera permission is missing."
        if (audioWanted && missing(android.Manifest.permission.RECORD_AUDIO)) return "Microphone permission is missing."
        if (!ok) return if (video) "The camera could not start in the background." else "The microphone could not start in the background."
        if (video && !NexusForeground.cameraHeld) {
            return "Android lets Nexus use the camera in the background only after Nexus was open on screen. Open Nexus on this phone and try again."
        }
        if (audioWanted && !NexusForeground.microphoneHeld) {
            return "Android lets Nexus use the microphone in the background only after Nexus was open on screen. Open Nexus on this phone and try again."
        }
        return null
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
        refreshForeground()
        if (audio != null) publishReady() else client?.stopMedia()
    }

    private fun stopMicrophoneSide(detail: String = "Stopped.") {
        audio?.stop()
        audio = null
        micLevel = 0f
        microphoneOn = false
        microphoneConnected = false
        audioDetail = detail
        expectAudio = false
        pendingAudio = false
        updateSleep()
        refreshForeground()
        if (camera != null) publishReady() else client?.stopMedia()
    }

    private fun stopPhoneMedia(detail: String = "Stopped.") {
        val live = camera != null || audio != null || cameraConnected || microphoneConnected
        releaseCaptures()
        micLevel = 0f
        cameraOn = false
        microphoneOn = false
        cameraConnected = false
        microphoneConnected = false
        if (!live) return
        if (expectVideo) cameraDetail = detail
        if (expectAudio) audioDetail = detail
        expectVideo = false
        expectAudio = false
        val reason = if (detail == "Stopped.") "stop" else detail
        client?.stopMedia(reason)
    }

    private fun releaseCaptures(refresh: Boolean = true) {
        mediaRun++
        camera?.stop()
        audio?.stop()
        camera = null
        audio = null
        pendingVideo = null
        pendingAudio = false
        updateSleep()
        if (refresh) refreshForeground()
    }

    private fun updateSleep() {
        val live = camera != null || audio != null
        keepAwake?.invoke(live)
        holdMediaLocks(live)
    }

    /**
     * With the screen off the processor sleeps and Wi-Fi saves power between packets, so the phone microphone
     * stopped reaching the computer a while after Nexus was swiped away. Both stay awake while capture runs.
     */
    @Suppress("DEPRECATION")
    private fun holdMediaLocks(on: Boolean) {
        val context = getApplication<Application>()
        if (on) {
            if (mediaWake == null) {
                mediaWake = context.getSystemService(android.os.PowerManager::class.java)
                    ?.newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "nexus:phone-media")
                    ?.apply { setReferenceCounted(false) }
            }
            if (mediaWifi == null) {
                mediaWifi = context.getSystemService(WifiManager::class.java)
                    ?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "nexus:phone-media")
                    ?.apply { setReferenceCounted(false) }
            }
            runCatching { if (mediaWake?.isHeld == false) mediaWake?.acquire() }
            runCatching { if (mediaWifi?.isHeld == false) mediaWifi?.acquire() }
        } else {
            runCatching { mediaWake?.takeIf { it.isHeld }?.release() }
            runCatching { mediaWifi?.takeIf { it.isHeld }?.release() }
        }
    }

    private fun receiveFind(packet: ByteArray) {
        val (play, sender) = runCatching { client?.openFindFrom(packet) }.getOrNull() ?: return
        main.post {
            // A stop from a device this phone is ringing: its sound was stopped over there.
            if (!play && sender in findsOut) {
                findsOutStarted.remove(sender)
                findsOut = findsOut - sender
                return@post
            }
            if (play) {
                findRinger = sender
                beginFind()
            } else {
                findRinger = null
                endFindHere()
            }
        }
    }

    private fun beginFind() {
        pendingFind = false
        if (!active && !background) holdRadio()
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
            // As on the iPhone and Linux: a device shares its details when it lists device-context, lists nothing, or only file-transfer.
            val shares = device.capabilities.isEmpty() || device.capabilities.contains("device-context") || device.capabilities == listOf("file-transfer")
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
        val shares = capabilities.isEmpty() || capabilities.contains("device-context") || capabilities == listOf("file-transfer") || saved != null
        return DeviceCard(name, presentationPlatform(platform, capabilities, saved?.first?.system), online, shares, saved?.first, saved?.second ?: 0L)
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
        val kept = uri != null && !privateAppTree(uri) && !plainDownloads(uri) &&
            context.contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }
        if (uri != null && kept) {
            treeUri = uri
            saveFolderLabel = folderLabel(uri)
        } else {
            treeUri = null
            context.getSharedPreferences("nexus", Context.MODE_PRIVATE).edit().remove("saveTree").apply()
            saveFolderLabel = "Downloads/Nexus"
        }
    }

    private fun plainDownloads(uri: Uri): Boolean {
        val path = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull()?.substringAfter(':')?.trim('/') ?: return false
        return path.isEmpty() || path == Environment.DIRECTORY_DOWNLOADS || path.equals("Downloads", true)
    }

    private fun privateAppTree(uri: Uri): Boolean {
        val path = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull()?.substringAfter(':') ?: return false
        val lowered = path.lowercase()
        return lowered.contains("nexus.android") ||
            lowered.contains("/android/data/") || lowered.startsWith("android/data/") ||
            lowered.contains("/android/media/") || lowered.startsWith("android/media/")
    }

    fun downloadsLocation(): Uri {
        return DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents",
            "primary:${Environment.DIRECTORY_DOWNLOADS}",
        )
    }

    private fun folderLabel(uri: Uri): String {
        val doc = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull() ?: return "Downloads/Nexus"
        val path = doc.substringAfter(':').trim('/')
        if (path.isEmpty() || path == Environment.DIRECTORY_DOWNLOADS || path.equals("Downloads", true) || path.equals("Download/Nexus", true) || path.equals("Downloads/Nexus", true)) {
            return "Downloads/Nexus"
        }
        return "Internal storage/${path.substringAfterLast('/')}"
    }

    /** Where a received transfer ended up after the copy out of Nexus, for the Open or Show folder button. */
    private val savedCopies = HashMap<UUID, SavedCopy>()

    private fun copyIntoFolder(id: UUID, received: List<File>) {
        val tree = treeUri
        val label = saveFolderLabel
        io.execute {
            val sources = received.filter { it.exists() }
            if (sources.isEmpty()) return@execute
            val copies = sources.map { source ->
                val copy = runCatching { if (tree != null) writeTree(tree, source) else publishDownloads(source) }.getOrNull()
                if (copy != null) source.deleteRecursively()
                copy
            }
            val saved = copies.all { it != null }
            val target = SavedCopy.of(copies.filterNotNull(), tree, "Download/Nexus/")
            main.post {
                if (saved) log("Saved to $label", LogTag.TRANSFER) else status = "The file was received, but it could not be saved to $label."
                if (target != null) {
                    savedCopies[id] = target
                    transfers[id]?.let { row -> transfers = transfers + (id to row.copy(opens = target.label)) }
                }
            }
        }
    }

    /** Opens the saved file, or the folder it went to. */
    fun openSaved(id: UUID) {
        val target = savedCopies[id] ?: return
        val context = getApplication<Application>()
        val flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
        val opened = runCatching { context.startActivity(target.intent().addFlags(flags)) }.isSuccess ||
            runCatching { context.startActivity(SavedCopy.downloads().addFlags(flags)) }.isSuccess
        if (!opened) status = "No app here can open it. It is in $saveFolderLabel."
    }

    private fun writeTree(uri: Uri, source: File): SavedItem? {
        val context = getApplication<Application>()
        val tree = DocumentFile.fromTreeUri(context, uri) ?: return null
        return writeInto(context, tree, source)
    }

    private fun writeInto(context: Context, dir: DocumentFile, source: File): SavedItem? {
        if (source.isDirectory) {
            val child = dir.findFile(source.name)?.takeIf { it.isDirectory } ?: dir.createDirectory(source.name) ?: return null
            val ok = source.listFiles()?.all { writeInto(context, child, it) != null } ?: true
            return if (ok) SavedItem(child.uri, DocumentsContract.Document.MIME_TYPE_DIR, folder = true) else null
        }
        val mime = URLConnection.guessContentTypeFromName(source.name) ?: "application/octet-stream"
        dir.findFile(source.name)?.delete()
        val dest = dir.createFile(mime, source.name) ?: return null
        val written = context.contentResolver.openOutputStream(dest.uri)?.use { output ->
            source.inputStream().use { input -> input.copyTo(output) }
        } != null
        return if (written) SavedItem(dest.uri, mime, folder = false) else null
    }

    private fun publishStaged() {
        if (treeUri != null) return
        val staged = File(savePath).listFiles()?.toList().orEmpty()
        if (staged.isEmpty()) return
        io.execute {
            staged.forEach { file ->
                if (runCatching { publishDownloads(file) }.getOrNull() != null) file.deleteRecursively()
            }
        }
    }

    /** Copies into Downloads/Nexus. A file gives its own item; a folder gives no single item to open. */
    private fun publishDownloads(source: File): SavedItem? {
        val root = File(savePath)
        val files = if (source.isDirectory) source.walkTopDown().filter { it.isFile }.toList() else listOf(source)
        if (files.isEmpty()) return null
        val items = files.map { file -> runCatching { insertDownload(file, downloadRelative(root, file)) } }
        if (items.any { it.isFailure }) return null
        if (source.isDirectory) return SavedItem(null, DocumentsContract.Document.MIME_TYPE_DIR, folder = true)
        return SavedItem(items.first().getOrNull(), contentType(source, mediaKind(source)), folder = false)
    }

    private fun insertDownload(file: File, relative: String): Uri? {
        val context = getApplication<Application>()
        val kind = mediaKind(file)
        val nested = relative.removePrefix("${Environment.DIRECTORY_DOWNLOADS}/").removePrefix("Download/").trim('/')
        val folder = if (nested.isEmpty() || nested.equals("Nexus", true)) "Download/Nexus/" else "Download/Nexus/$nested/"
        val mime = contentType(file, kind)
        if (Build.VERSION.SDK_INT < 29) {
            val destDir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), folder.removePrefix("Download/"))
            destDir.mkdirs()
            val dest = File(destDir, file.name)
            file.copyTo(dest, overwrite = true)
            MediaScannerConnection.scanFile(context, arrayOf(dest.absolutePath), arrayOf(mime), null)
            return null
        }
        val downloads = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val collections = when (kind) {
            MediaKind.Image -> listOf(MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), downloads)
            MediaKind.Video -> listOf(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), downloads)
            MediaKind.File -> listOf(downloads)
        }
        var saved: Exception? = null
        for (collection in collections) {
            try {
                return writeMedia(collection, file, folder, mime)
            } catch (error: Exception) {
                saved = error
            }
        }
        throw saved ?: IllegalStateException("Downloads did not accept the file")
    }

    private fun writeMedia(collection: Uri, file: File, folder: String, mime: String): Uri {
        val context = getApplication<Application>()
        val resolver = context.contentResolver
        val selection = "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.RELATIVE_PATH}=?"
        runCatching {
            resolver.query(collection, arrayOf(MediaStore.MediaColumns._ID), selection, arrayOf(file.name, folder), null)?.use { cursor ->
                val column = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                while (cursor.moveToNext()) {
                    resolver.delete(ContentUris.withAppendedId(collection, cursor.getLong(column)), null, null)
                }
            }
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values) ?: error("Downloads did not accept the file")
        try {
            resolver.openOutputStream(uri)?.use { output ->
                file.inputStream().use { input -> input.copyTo(output) }
            } ?: error("Downloads did not open")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
        val path = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
        if (!path.isNullOrEmpty()) {
            MediaScannerConnection.scanFile(context, arrayOf(path), arrayOf(mime), null)
        }
        return uri
    }

    /**
     * Copies what was picked into a folder of this send's own and sends it, all on the transfer thread. The copy
     * used to run on the main thread, which froze the window for a large file, and every send of one name used
     * the same cache file: a second send overwrote the copy the first was still reading, which then ended early.
     */
    private fun sendUris(uris: List<Uri>, id: UUID, onCopied: () -> Unit = {}, prepared: Boolean = false) {
        val device = devices.firstOrNull { it.id == id }
        val core = client
        if (uris.isEmpty() || device == null || core == null || !device.canSendFiles) {
            if (device != null && !device.canSendFiles) status = "That computer cannot receive files."
            onCopied()
            return
        }
        status = null
        val token = sendToken
        if (!prepared && !device.lan && !device.direct && device.trust == TRUST_TRUSTED) {
            val session = direct
            if (session == null || pendingDirectPermission != null) {
                status = "The device is no longer available for Nexus Direct."
                onCopied()
                return
            }
            status = "Waiting for the other device to allow this connection."
            afterDirectPermission = { allowed ->
                if (!allowed || client !== core || token != sendToken) {
                    if (!allowed) status = "Allow nearby Wi-Fi or location access for Nexus Direct."
                    onCopied()
                } else session.forSend(id) { ready ->
                    if (ready && client === core && token == sendToken &&
                        runCatching { core.trusted().any { it.id == id && it.trust == TRUST_TRUSTED } }.getOrDefault(false)) {
                        sendUris(uris, id, onCopied, prepared = true)
                        refresh()
                    } else {
                        status = "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices."
                        onCopied()
                    }
                }
            }
            pendingDirectPermission = id
            return
        }
        val count = uris.size
        val name = device.name
        if (device.trust == TRUST_TRUSTED) {
            log("Sending $count item(s) to $name", LogTag.TRANSFER)
        } else {
            log("Sending $count item(s) to $name, not confirmed", LogTag.TRANSFER)
        }
        val folder = File(getApplication<Application>().cacheDir, "send/${UUID.randomUUID()}")
        io.execute {
            try {
                val files = try {
                    if (token != sendToken) return@execute
                    uris.mapNotNull { copyUri(it, folder) }
                } finally { onCopied() }
                if (files.isEmpty()) {
                    main.post { status = "That file could not be read." }
                    return@execute
                }
                send(core, files, id, token, confirmed = device.trust == TRUST_TRUSTED)
            } finally {
                folder.deleteRecursively()
            }
        }
    }

    /** Sends on the transfer thread, one file after another. */
    private fun send(core: NexusClient, files: List<File>, id: UUID, token: Int, confirmed: Boolean) {
        for (file in files) {
            if (token != sendToken) return
            try {
                try {
                    TransferChime.sending()
                    core.sendFile(id, file.absolutePath)
                } catch (error: NexusException) {
                    // Connecting again would ask an unconfirmed device to pair; its files go without pairing.
                    if (token != sendToken || !confirmed || !error.reconnect()) throw error
                    val peer = core.connectDevice(id)
                    core.sendFile(peer, file.absolutePath)
                }
            } catch (error: NexusException) {
                if (token != sendToken) return
                main.post {
                    status = error.userMessage()
                    log("Sending ${file.name} failed: ${error.userMessage()}", LogTag.ERROR)
                }
                return
            }
        }
    }

    private fun sendClipboard(text: String, remember: Boolean = true) {
        if (text.encodeToByteArray().size > 200 * 1024 * 1024) {
            status = "That text is too long to sync."
            return
        }
        if (remember) rememberText(text)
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

    private fun sendClipboardImage(bytes: ByteArray, remember: Boolean = true) {
        if (bytes.isEmpty() || bytes.size > 200 * 1024 * 1024) {
            status = "That photo is too large to sync."
            return
        }
        if (remember) rememberImage(bytes)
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

    private fun clipboardTargets(): List<UUID> = clipboardDevices().map { it.id }

    private fun clipboardDevices() = devices.filter {
        it.trust == TRUST_TRUSTED && it.online && it.host.isNotEmpty() && it.port != 0 &&
            hub.allows(FeatureHub.DevicePermission.Clipboard, it.id)
    }

    private fun clipboardUnavailable(): String {
        return if (devices.any { it.trust == TRUST_TRUSTED }) {
            "No trusted computer is on this network."
        } else {
            "Confirm a device on the Devices tab first."
        }
    }

    private fun rememberText(text: String, source: String = deviceName) {
        keepClipboard(ClipboardHistory.add(clipboardHistory, ClipboardItem(UUID.randomUUID(), text, null, source, System.currentTimeMillis())))
    }

    private fun rememberImage(bytes: ByteArray, source: String = deviceName) {
        keepClipboard(ClipboardHistory.add(clipboardHistory, ClipboardItem(UUID.randomUUID(), null, bytes, source, System.currentTimeMillis())))
    }

    private fun clipboardFolder(): File = File(getApplication<Application>().filesDir, "Nexus/clipboard-history")

    /** Shows the list and writes it to the phone, so it is still there the next time Nexus opens. */
    private fun keepClipboard(next: List<ClipboardItem>) {
        if (next === clipboardHistory) return
        clipboardHistory = next
        val folder = clipboardFolder()
        clipboardSaver.execute { ClipboardHistory.save(folder, next) }
    }

    /**
     * A photo from a computer's clipboard. It goes on this phone's clipboard from the app's temporary folder
     * (cache/clipboard), not into Downloads: Android may clear that folder when it needs the space.
     */
    private fun rememberIncomingImage(device: UUID, path: String) {
        val file = File(path)
        if (!hub.allows(FeatureHub.DevicePermission.Clipboard, device)) {
            file.delete()
            return
        }
        if (!file.isFile) {
            status = "The photo could not be received."
            return
        }
        val bytes = runCatching { if (file.length() <= 20L * 1024 * 1024) file.readBytes() else null }.getOrNull()
        // The core wrote it next to received files; leave nothing there for the copy into Downloads.
        file.delete()
        if (bytes == null) {
            status = "That photo is too large to sync."
            return
        }
        writeImage(bytes)
        rememberImage(bytes, knownName(device) ?: L.t("Device"))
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

    private fun copyUri(uri: Uri, folder: File): File? {
        val context = getApplication<Application>()
        // Only the last part of the name: a provider may report one with a slash in it.
        val name = (displayName(uri) ?: "file").substringAfterLast('/').ifBlank { "file" }
        val dest = File(folder, name).apply { parentFile?.mkdirs() }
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

    /** A finished transfer goes to Recent transfers: from which device to which, and when. */
    private fun rememberTransfer(row: TransferRow, incoming: Boolean) {
        val here = deviceName.ifBlank { "This phone" }
        val peer = row.peer.ifBlank { "Device" }
        recent = TransferHistory.add(
            recent,
            TransferRecord(row.id, row.file, if (incoming) peer else here, if (incoming) here else peer, System.currentTimeMillis(), incoming),
        )
        val text = TransferHistory.encode(recent)
        getApplication<Application>().getSharedPreferences("nexus", Context.MODE_PRIVATE).edit().putString(RECENT_KEY, text).apply()
    }

    private fun nameOf(id: UUID): String = knownName(id) ?: "a device"

    /** A device's name from the list on screen, then from the confirmed ones, which keep it while the device is away. */
    private fun knownName(id: UUID): String? =
        devices.firstOrNull { it.id == id }?.name?.takeIf { it.isNotBlank() }
            ?: nearby.firstOrNull { it.id == id }?.name?.takeIf { it.isNotBlank() }
            ?: trusted.firstOrNull { it.id == id }?.name?.takeIf { it.isNotBlank() }

    private fun log(message: String, tag: LogTag) {
        logs = LogBook.add(logs, LogLine(LogBook.clock(System.currentTimeMillis()), tag, message))
    }

    /** Devices that came, left, or were confirmed since the last look go to the log, as on the iPhone. */
    private fun logDevices(before: List<NexusDevice>, now: List<NexusDevice>) {
        val old = before.associateBy { it.id }
        val seen = now.associateBy { it.id }
        now.forEach { device ->
            val was = old[device.id]
            if (was == null) {
                log(listOf(device.name, platformLabel(presentationPlatform(device.platform, device.capabilities))).joinToString(" · "), LogTag.DISCOVERY)
            } else if (was.trust != TRUST_TRUSTED && device.trust == TRUST_TRUSTED) {
                log("${device.name} is confirmed", LogTag.PAIRING)
            }
        }
        before.filter { it.id !in seen }.forEach { log("${it.name} left", LogTag.DISCOVERY) }
    }

    private fun mediaKind(file: File): MediaKind {
        val mime = URLConnection.guessContentTypeFromName(file.name)?.lowercase()
        if (mime != null && mime.startsWith("image/")) return MediaKind.Image
        if (mime != null && mime.startsWith("video/")) return MediaKind.Video
        return when (file.extension.lowercase()) {
            "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp" -> MediaKind.Image
            "mp4", "mov", "m4v", "3gp", "webm", "mkv" -> MediaKind.Video
            else -> MediaKind.File
        }
    }

    private fun contentType(file: File, kind: MediaKind): String {
        val head = runCatching { file.inputStream().use { it.readNBytes(12) } }.getOrNull()
        if (head != null && head.size >= 8 && head[0] == 0x89.toByte() && head[1] == 0x50.toByte()) return "image/png"
        if (head != null && head.size >= 3 && head[0] == 0xFF.toByte() && head[1] == 0xD8.toByte()) return "image/jpeg"
        return URLConnection.guessContentTypeFromName(file.name) ?: when (kind) {
            MediaKind.Image -> "image/jpeg"
            MediaKind.Video -> "video/mp4"
            MediaKind.File -> "application/octet-stream"
        }
    }

    private fun phoneName(context: Context): String {
        return Settings.Global.getString(context.contentResolver, "device_name")
            ?: Settings.Secure.getString(context.contentResolver, "bluetooth_name")
            ?: android.os.Build.MODEL
            ?: "Nexus"
    }
}

private enum class MediaKind { Image, Video, File }

fun downloadRelative(root: File, file: File): String {
    val parent = root.toPath().relativize(file.toPath()).parent?.toString()?.replace('\\', '/')?.trim('/')
    val folder = if (parent.isNullOrEmpty()) Environment.DIRECTORY_DOWNLOADS else "${Environment.DIRECTORY_DOWNLOADS}/$parent"
    return if (folder.endsWith("/")) folder else "$folder/"
}

/** Shared preference for background work. */
const val BACKGROUND_KEY = "background"

/** Shared preference for Recent transfers. */
private const val RECENT_KEY = "recentTransfers"

/** While one of these is on screen, trusted devices are asked for their model, system, and battery. */
private val detailAreas = setOf("Confirm devices", "Device", "Device info")
