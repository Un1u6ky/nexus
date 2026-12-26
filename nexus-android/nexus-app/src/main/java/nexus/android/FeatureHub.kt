package nexus.android

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.util.UUID
import java.util.concurrent.ExecutorService
import nexus.android.calendar.CalendarSharing
import nexus.android.calls.PhoneDial
import nexus.android.contacts.ContactSharing
import nexus.android.core.Control
import nexus.android.core.ControlState
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire
import nexus.android.core.Handoff
import nexus.android.core.L
import nexus.android.core.Messages
import nexus.android.core.NexusClient
import nexus.android.core.NexusDevice
import nexus.android.core.NexusException
import nexus.android.core.NotificationWire
import nexus.android.core.PresenceKind
import nexus.android.core.PresenceState
import nexus.android.core.TRUST_TRUSTED
import nexus.android.handoff.HandoffHistory
import nexus.android.handoff.HandoffIncoming
import nexus.android.handoff.HandoffPeer
import nexus.android.handoff.HandoffRecord
import nexus.android.mediacontrol.ComputerMediaSession
import nexus.android.messages.MessageIntent
import nexus.android.notifications.InboxItem
import nexus.android.notifications.InboxKind
import nexus.android.notifications.InboxRules
import nexus.android.notifications.NotificationBacklog
import nexus.android.notifications.NotificationRelay
import nexus.android.notifications.NotificationReplies
import nexus.android.notifications.NotificationRules
import nexus.android.notifications.PhoneNotification
import nexus.android.photos.PhotoSharing
import nexus.android.presence.PresenceBook
import nexus.android.presence.PresenceWatcher
import nexus.android.quiet.QuietMode
import nexus.android.quiet.QuietRules
import nexus.android.quiet.QuietState
import nexus.android.remote.RemotePeer
import nexus.android.sound.ComputerSoundPlayer
import nexus.android.sound.PhoneSoundShare
import nexus.android.sound.SoundPeer

/**
 * Feature messages on the Android phone: the phone is the remote and the source, computers are the targets. It
 * answers photo, contact, and calendar requests, opens what computers hand over, sends the phone's notifications
 * to computers, and plays a computer's sound. The same jobs as FeatureHub.swift on the iPhone.
 */
class FeatureHub(
    private val app: Application,
    private val main: Handler,
    private val io: ExecutorService,
) {
    var client: NexusClient? = null
    var devices: () -> List<NexusDevice> = { emptyList() }
    var isActive: () -> Boolean = { false }
    var report: (String) -> Unit = {}
    /** A line for the connection log when a feature message did not leave. */
    var trouble: (String) -> Unit = {}
    var foregroundChanged: () -> Unit = {}
    var publishNotificationBle: (String) -> Unit = {}
    var publishQuietBle: () -> Unit = {}
    var stopNotificationBle: () -> Unit = {}

    private val prefs = app.getSharedPreferences("nexus", Context.MODE_PRIVATE)

    enum class DevicePermission(val key: String) {
        Clipboard("devicePermissions.clipboard"),
        Links("devicePermissions.links"),
        Notifications("devicePermissions.notifications"),
    }

    private var deniedPermissions by mutableStateOf(
        DevicePermission.entries.associateWith { prefs.getStringSet(it.key, emptySet()).orEmpty() },
    )

    fun allows(kind: DevicePermission, id: UUID): Boolean =
        id.toString() !in deniedPermissions.getValue(kind)

    fun setPermission(kind: DevicePermission, id: UUID, allowed: Boolean) {
        val denied = deniedPermissions.getValue(kind)
        val next = if (allowed) denied - id.toString() else denied + id.toString()
        if (next == denied) return
        deniedPermissions = deniedPermissions + (kind to next)
        prefs.edit().putStringSet(kind.key, next).apply()
        if (kind == DevicePermission.Notifications && !allowed) phoneWorkspace.clearNotices(id)
    }

    fun resetPermissions(id: UUID) {
        DevicePermission.entries.forEach { setPermission(it, id, allowed = true) }
        phoneWorkspace.removePeer(id)
    }

    internal var tabletClient = false
    internal val phoneWorkspace = PhoneWorkspace()
    internal var notificationBanners by mutableStateOf(prefs.getBoolean("notificationBanners", true))
        private set
    internal var copyNotificationCodes by mutableStateOf(prefs.getBoolean("copyNotificationCodes", true))
        private set

    internal fun setNotificationBanners(on: Boolean) {
        notificationBanners = on
        prefs.edit().putBoolean("notificationBanners", on).apply()
    }

    internal fun setCopyNotificationCodes(on: Boolean) {
        copyNotificationCodes = on
        prefs.edit().putBoolean("copyNotificationCodes", on).apply()
    }

    internal fun copyCode(code: String) {
        val clipboard = app.getSystemService(ClipboardManager::class.java) ?: return
        val clip = ClipData.newPlainText("Nexus code", code)
        clip.description.extras = android.os.PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        runCatching { clipboard.setPrimaryClip(clip) }
        main.postDelayed({
            // Android restricts reading the clipboard off screen. Never clear a different clip.
            runCatching {
                if (Build.VERSION.SDK_INT >= 28 && clipboard.primaryClipDescription?.label == "Nexus code" &&
                    clipboard.primaryClip?.getItemAt(0)?.text == code) clipboard.clearPrimaryClip()
            }
        }, 120_000)
    }

    internal fun mobilePeers(feature: String): List<NexusDevice> = devices().filter {
        it.trust == TRUST_TRUSTED && it.online && it.host.isNotEmpty() && it.port != 0 &&
            it.platform.lowercase() in setOf("ios", "android") && feature in it.capabilities
    }

    internal fun sendPhone(json: String, id: UUID): Boolean {
        val feature = FeatureWire.envelope(json)?.feature ?: return false
        if (!tabletClient || mobilePeers(feature).none { it.id == id }) return false
        deliver(json, id)
        return true
    }

    internal fun callPhone(id: UUID, number: String, name: String? = null): Boolean {
        val clean = nexus.android.core.Calls.clean(number) ?: return false
        val json = FeatureWire.body(FeatureName.CALLS, "dial").put("number", clean)
        if (name != null) json.put("name", name)
        if (!sendPhone(json.toString(), id)) return false
        phoneWorkspace.recordCall(id, clean, name)
        return true
    }

    private val handoffFile = File(app.filesDir, "Nexus/handoff-history.json")
    var handoffHistory by mutableStateOf(HandoffHistory.load(handoffFile))
        private set
    var handoffDraft by mutableStateOf("")
    /** What computers sent: text, numbers to call, messages to write. Newest first, kept per device. Links are in the handoff history. */
    var inbox by mutableStateOf(listOf<InboxItem>())
        private set
    var remoteSelection by mutableStateOf<UUID?>(null)
    var remoteStates by mutableStateOf(mapOf<UUID, ControlState>())
        private set
    private var remoteErrors by mutableStateOf(mapOf<UUID, String>())
    private val presence = PresenceBook()
    var presenceTick by mutableIntStateOf(0)
        private set

    var sharePhotos by mutableStateOf(prefs.getBoolean("sharePhotos", false))
        private set
    var shareContacts by mutableStateOf(prefs.getBoolean("shareContacts", false))
        private set
    var shareCalendar by mutableStateOf(prefs.getBoolean("shareCalendar", false))
        private set
    var shareNotifications by mutableStateOf(prefs.getBoolean("shareNotifications", false))
        private set

    /** Keep Do Not Disturb the same on this phone and on trusted computers that have Quiet mode. */
    var shareQuiet by mutableStateOf(prefs.getBoolean("shareQuiet", false))
        private set
    private val quiet = QuietMode(app) { main.post { quietChangedHere() } }
    private var quietState = QuietState(false, prefs.getLong("quietSince", 0))

    var soundPlaying by mutableStateOf(false)
        private set
    var soundSource by mutableStateOf<String?>(null)
        private set
    var soundDetail by mutableStateOf<String?>(null)
        private set
    var phoneSending by mutableStateOf(false)
        private set
    /** Turn this phone's media volume to zero while its sound goes to a computer, and bring it back after. */
    var muteWhileSending by mutableStateOf(prefs.getBoolean("muteWhileSending", false))
        private set
    private var volumeBeforeMute: Int? = null
    var soundTarget by mutableStateOf(prefs.getString("soundTarget", null)?.let { runCatching { UUID.fromString(it) }.getOrNull() })
        private set

    var soundSourceId by mutableStateOf<UUID?>(null)
        private set
    private var presenceNow = PresenceState(PresenceKind.Active, FeatureWire.now())
    private val photos = PhotoSharing(app)
    private val contacts = ContactSharing(app)
    private val calendar = CalendarSharing(app)
    private val player = ComputerSoundPlayer()
    private var session: ComputerMediaSession? = null
    private var phoneSound: PhoneSoundShare? = null
    private val heldNotifications = NotificationBacklog()
    private val watcher = PresenceWatcher(app) { main.post { presenceChanged() } }

    companion object {
        val capabilities = FeatureName.all
        private const val ARRIVALS = "nexus-arrivals"
    }

    init {
        val reply: (String, UUID) -> Unit = { json, id -> deliver(json, id) }
        photos.reply = reply
        photos.sendFile = { file, id -> sendFile(file, id) }
        contacts.reply = reply
        calendar.reply = reply
        NotificationRelay.onPosted = { item -> main.post { notificationPosted(item) } }
        NotificationRelay.onRemoved = { id -> main.post { notificationRemoved(id) } }
    }

    fun start() {
        watcher.start()
        quietState = quietState.copy(on = quiet.current())
        quiet.start()
        client?.onStreamAudio = { event -> if (player.playing) player.push(event.bytes) }
    }

    fun stop() {
        closeTrackpad()
        watcher.stop()
        quiet.stop()
        player.stop()
        phoneSound?.stop()
        session?.release()
        session = null
    }

    // Peers

    /** Trusted computers on the network that announced this feature. */
    fun computers(feature: String): List<NexusDevice> = devices().filter {
        val mobile = it.platform.equals("ios", true) || it.platform.equals("android", true)
        val phoneClient = "phone-client" in it.capabilities &&
            (feature == FeatureName.HANDOFF || feature == FeatureName.MEDIA_STREAMING)
        it.trust == TRUST_TRUSTED && it.online && it.capabilities.contains(feature) && (!mobile || phoneClient)
    }

    fun handoffPeers(): List<HandoffPeer> = (computers(FeatureName.HANDOFF) +
        if (tabletClient) mobilePeers(FeatureName.HANDOFF) else emptyList()).distinctBy { it.id }.map { HandoffPeer(it.id, it.name) }

    fun remotePeers(): List<RemotePeer> = computers(FeatureName.DEVICE_CONTROL).map { RemotePeer(it.id, it.name, FeatureName.REMOTE_INPUT in it.capabilities) }

    private fun soundCandidates() = (computers(FeatureName.MEDIA_STREAMING) +
        if (tabletClient) mobilePeers(FeatureName.MEDIA_STREAMING) else emptyList()).distinctBy { it.id }.filter { it.host.isNotEmpty() && it.port != 0 }

    fun soundPeers(): List<SoundPeer> = soundCandidates().map { SoundPeer(it.id, it.name) }

    private fun name(id: UUID): String = devices().firstOrNull { it.id == id }?.name ?: L.t("Computer")

    /** Feature messages leave at once; a closed session is opened again once. */
    fun deliver(json: String, id: UUID) {
        val core = client ?: return
        io.execute {
            try {
                try {
                    core.sendFeature(id, json)
                } catch (error: NexusException) {
                    if (!error.reconnect()) throw error
                    core.sendFeature(core.connectDevice(id), json)
                }
            } catch (_: NexusException) {
                val peer = name(id)
                main.post { trouble("A message did not reach $peer") }
            }
        }
    }

    private fun sendFile(file: File, id: UUID) {
        val core = client ?: return
        io.execute {
            runCatching {
                try {
                    core.sendFile(id, file.absolutePath)
                } catch (error: NexusException) {
                    if (!error.reconnect()) throw error
                    core.sendFile(core.connectDevice(id), file.absolutePath)
                }
            }
            file.delete()
        }
    }

    // Activity handoff

    fun sendHandoff(text: String, id: UUID) {
        val json = Handoff.message(text) ?: return
        deliver(json, id)
        remember(HandoffRecord(name(id), incoming = false, shown = text.trim()))
        handoffDraft = ""
        report(L.f("Sent to %@.", name(id)))
    }

    fun openHistoryLink(url: String) {
        if (runCatching { app.startActivity(HandoffIncoming.open(url)) }.isFailure) {
            report(L.t("No app can open this link."))
        }
    }

    fun copyHandoffText(text: String) {
        app.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Nexus", text))
    }

    fun pasteDraft() {
        val clip = app.getSystemService(ClipboardManager::class.java)?.primaryClip ?: return
        if (clip.itemCount == 0) return
        if (clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return
        val text = clip.getItemAt(0).coerceToText(app)?.toString().orEmpty()
        if (text.isNotBlank()) handoffDraft = text
    }

    private fun remember(record: HandoffRecord) {
        saveHandoffHistory(HandoffHistory.add(handoffHistory, record))
    }

    fun deleteHandoff(id: UUID) = saveHandoffHistory(handoffHistory.filter { it.id != id })

    fun clearHandoffHistory() = saveHandoffHistory(emptyList())

    private fun saveHandoffHistory(next: List<HandoffRecord>) {
        handoffHistory = next
        io.execute { HandoffHistory.save(handoffFile, next) }
    }

    var trackpadPeer by mutableStateOf<UUID?>(null)
        private set
    var trackpadReady by mutableStateOf(false)
        private set
    var trackpadZoom by mutableStateOf(false)
        private set
    var trackpadSpaces by mutableStateOf(false)
        private set
    var trackpadWindowSwitcher by mutableStateOf(false)
        private set
    var trackpadError by mutableStateOf<String?>(null)
        private set
    private var input: nexus.android.input.TrackpadOutput? = null

    fun openTrackpad(id: UUID) {
        closeTrackpad()
        val core = client ?: return
        trackpadPeer = id
        trackpadError = null
        trackpadZoom = false
        trackpadSpaces = false
        trackpadWindowSwitcher = false
        val output = nexus.android.input.TrackpadOutput { core.writeInput(id, it) }
        input = output
        main.postDelayed({
            if (input === output && !trackpadReady && trackpadError == null) {
                trackpadError = "The other device did not answer in time."
            }
        }, 5000)
        output.onFailure = {
            if (input === output) {
                trackpadReady = false
                trackpadError = "Connection lost."
            }
        }
        deliver(FeatureWire.body(FeatureName.REMOTE_INPUT, "state-request").toString(), id)
    }

    fun sendInput(event: org.json.JSONObject) {
        if (trackpadReady) input?.send(event)
    }

    fun closeTrackpad() {
        trackpadReady = false
        input?.release()
        input = null
        trackpadPeer = null
    }

    // Remote

    fun command(feature: String, action: String, value: Double?, to: UUID? = null) {
        val target = to ?: remoteSelection ?: remotePeers().firstOrNull()?.id ?: return
        remoteErrors = remoteErrors - target
        deliver(Control.command(feature, action, value), target)
    }

    fun remoteError(id: UUID): String? = remoteErrors[id]

    fun refreshRemote() {
        val peers = remotePeers()
        val id = remoteSelection ?: peers.firstOrNull()?.id ?: return
        if (peers.any { it.id == id }) deliver(Control.stateRequest(), id)
    }

    // Presence

    fun presenceChanged() {
        val state = watcher.current(isActive())
        if (state == presenceNow.state) return
        presenceNow = PresenceState(state, FeatureWire.now())
        computers(FeatureName.PRESENCE).forEach { deliver(presenceNow.encode(), it.id) }
    }

    /** A computer that just came online learns where this phone is. */
    fun greet(id: UUID) {
        val device = devices().firstOrNull { it.id == id } ?: return
        if (device.capabilities.contains(FeatureName.PRESENCE)) deliver(presenceNow.encode(), id)
        if (shareQuiet && device.capabilities.contains(FeatureName.QUIET_MODE)) deliver(quietState.encode(), id)
        sendHeldNotifications()
    }

    fun presenceOf(id: UUID): PresenceKind? {
        presenceTick
        return presence.state(id)
    }

    // Quiet mode

    private fun quietPeers() = devices().filter {
        it.trust == TRUST_TRUSTED && it.online && it.capabilities.contains(FeatureName.QUIET_MODE)
    }

    fun quietAllowed(): Boolean = quiet.allowed()

    fun quietForBluetooth(): String? = if (shareQuiet) quietState.encode() else null

    fun receiveQuietBluetooth(peer: UUID, on: Boolean, since: Long) {
        if (shareQuiet) applyQuiet(QuietState(on, since), peer)
    }

    fun quietSettings(): Intent = quiet.settings()

    fun changeShareQuiet(on: Boolean) {
        shareQuiet = on
        prefs.edit().putBoolean("shareQuiet", on).apply()
        if (on) quietState = quietState.copy(on = quiet.current())
        publishQuietBle()
        if (on) {
            quietPeers().forEach {
                deliver(quietState.encode(), it.id)
                deliver(FeatureWire.body(FeatureName.QUIET_MODE, "state-request").toString(), it.id)
            }
        }
    }

    /** The person, or Android's schedule, changed Do Not Disturb on this phone. */
    private fun quietChangedHere() {
        val now = quiet.current()
        if (now == quietState.on) return
        val last = quietState.since
        quietState = QuietState(now, maxOf(FeatureWire.now(), if (last == Long.MAX_VALUE) last else last + 1))
        prefs.edit().putLong("quietSince", quietState.since).apply()
        if (shareQuiet) quietPeers().forEach { deliver(quietState.encode(), it.id) }
        if (shareQuiet) publishQuietBle()
    }

    private fun quietReceived(json: String, kind: String, from: UUID) {
        if (!shareQuiet) return
        if (kind == "state-request") {
            deliver(quietState.encode(), from)
            return
        }
        applyQuiet(QuietState.decode(json) ?: return, from)
    }

    private fun applyQuiet(incoming: QuietState, from: UUID) {
        val newer = incoming.since > quietState.since
        val differs = incoming.on != quietState.on
        if (!QuietRules.takes(quietState, incoming) && !(newer && !differs)) return
        if (differs && !quiet.set(incoming.on)) return
        quietState = incoming
        publishQuietBle()
        prefs.edit().putLong("quietSince", incoming.since).apply()
        // Preserve the timestamp across the group, including an active mode that won a tie.
        if (newer || differs) quietPeers().filter { it.id != from }.forEach { deliver(incoming.encode(), it.id) }
    }

    // Sharing switches

    fun setShare(feature: String, on: Boolean) {
        val key = when (feature) {
            FeatureName.PHOTOS -> "sharePhotos".also { sharePhotos = on }
            FeatureName.CONTACTS -> "shareContacts".also { shareContacts = on }
            FeatureName.CALENDAR -> "shareCalendar".also { shareCalendar = on }
            else -> "shareNotifications".also {
                shareNotifications = on
                if (!on) stopNotificationBle()
            }
        }
        prefs.edit().putBoolean(key, on).apply()
    }

    fun permissions(feature: String): Array<String> = when (feature) {
        FeatureName.PHOTOS -> PhotoSharing.permissions()
        FeatureName.CONTACTS -> arrayOf(ContactSharing.PERMISSION)
        FeatureName.CALENDAR -> arrayOf(CalendarSharing.PERMISSION)
        else -> emptyArray()
    }

    fun allowed(feature: String): Boolean = when (feature) {
        FeatureName.PHOTOS -> PhotoSharing.allowed(app)
        FeatureName.CONTACTS -> ContactSharing.allowed(app)
        FeatureName.CALENDAR -> CalendarSharing.allowed(app)
        else -> NotificationRelay.granted(app)
    }

    // Phone notifications to computers

    /**
     * Trusted computers on the network that take notifications. One whose features are not known yet
     * (seen, but no greeting has come) is tried too: the core refuses the message if it cannot take it.
     */
    private fun notificationPeers(): List<NexusDevice> = devices().filter {
        NotificationRules.takes(it.trust == TRUST_TRUSTED, it.online, it.platform, it.capabilities)
    }

    private fun notificationPosted(item: PhoneNotification) {
        if (!shareNotifications) return
        val json = NotificationWire.post(item.id, item.app, item.title, item.body, item.time, item.reply)
        publishNotificationBle(json)
        val peers = notificationPeers()
        if (client == null || peers.isEmpty()) {
            // Nexus is still starting or no computer is in sight. The notification waits a short while for one.
            heldNotifications.add(item)
            return
        }
        peers.forEach { deliver(json, it.id) }
    }

    private fun sendHeldNotifications() {
        if (!shareNotifications || client == null) return
        val peers = notificationPeers()
        if (peers.isEmpty()) return
        heldNotifications.take(FeatureWire.now()).forEach { item ->
            val json = NotificationWire.post(item.id, item.app, item.title, item.body, item.time, item.reply)
            peers.forEach { deliver(json, it.id) }
        }
    }

    private fun notificationRemoved(id: String) {
        if (!shareNotifications) return
        heldNotifications.remove(id)
        val json = NotificationWire.dismiss(id)
        publishNotificationBle(json)
        notificationPeers().forEach { deliver(json, it.id) }
    }

    /** A computer answered a shared notification: the text goes to the app as if typed in its reply field. */
    private fun notificationReply(json: String, from: UUID) {
        val (id, text) = NotificationWire.reply(json) ?: return
        val problem = if (shareNotifications) NotificationReplies.send(app, id, text) else "This phone no longer shares its notifications."
        if (problem != null) deliver(FeatureWire.error(FeatureName.NOTIFICATIONS, null, problem), from)
    }

    // Sound from a computer

    fun soundOpened(device: UUID?, sampleRate: Int, channels: Int) {
        soundSourceId = device
        val from = device?.let(::name) ?: L.t("Computer")
        if (!player.open(sampleRate, channels)) {
            soundDetail = "Android did not start the sound."
            client?.streamStop()
            return
        }
        soundPlaying = true
        soundSource = from
        soundDetail = null
        val media = session ?: ComputerMediaSession(app).also { made ->
            made.onAction = { action -> soundSourceId?.let { command(FeatureName.MEDIA_CONTROL, action, null, it) } }
            session = made
        }
        media.show(L.f("Sound from %@", from), "Nexus")
        NexusForeground.mediaToken = media.token
        foregroundChanged()
    }

    fun soundStopped(reason: String) {
        if (phoneSending) {
            endPhoneSound(reason)
            return
        }
        player.stop()
        session?.hide()
        NexusForeground.mediaToken = null
        val was = soundPlaying
        soundPlaying = false
        soundSource = null
        soundSourceId = null
        soundDetail = reason.takeIf { it.isNotBlank() && it != "stop" }
        if (was) foregroundChanged()
    }

    fun stopSound() {
        client?.streamStop()
        soundStopped("stop")
    }

    // This phone's sound on a computer

    fun changeMuteWhileSending(on: Boolean) {
        muteWhileSending = on
        prefs.edit().putBoolean("muteWhileSending", on).apply()
        if (phoneSending) {
            if (on) mutePhone() else restoreVolume()
        }
    }

    /** Android captures the sound at full level whatever the volume, so the computer still hears it. */
    private fun mutePhone() {
        val audio = app.getSystemService(android.media.AudioManager::class.java) ?: return
        if (audio.isVolumeFixed || volumeBeforeMute != null) return
        volumeBeforeMute = audio.getStreamVolume(android.media.AudioManager.STREAM_MUSIC)
        runCatching { audio.setStreamVolume(android.media.AudioManager.STREAM_MUSIC, 0, 0) }
    }

    private fun restoreVolume() {
        val level = volumeBeforeMute ?: return
        volumeBeforeMute = null
        val audio = app.getSystemService(android.media.AudioManager::class.java) ?: return
        runCatching { audio.setStreamVolume(android.media.AudioManager.STREAM_MUSIC, level, 0) }
    }

    fun chooseSoundTarget(id: UUID) {
        soundTarget = id
        prefs.edit().putString("soundTarget", id.toString()).apply()
    }

    /** The person allowed the capture. The foreground service with the projection type must already run. */
    fun startPhoneSound(resultCode: Int, data: Intent, device: UUID? = null) {
        if (Build.VERSION.SDK_INT < 29 || phoneSending) return
        val core = client ?: return
        val peers = soundCandidates()
        val target = if (device != null) peers.firstOrNull { it.id == device }
            else peers.firstOrNull { it.id == soundTarget } ?: peers.firstOrNull()
        if (target == null) {
            report("No trusted computer that plays phone sound is nearby.")
            return
        }
        if (soundPlaying) stopSound()
        soundTarget = target.id
        phoneSending = true
        NexusForeground.projection = true
        NexusForeground.show(app, camera = NexusForeground.camera, nearby = NexusForeground.nearby) { ok ->
            if (!ok) {
                endPhoneSound("Android did not start the sound.")
                return@show
            }
            val share = PhoneSoundShare(app)
            share.send = { time, bytes -> runCatching { core.streamSend(time, bytes) } }
            share.ended = { main.post { endPhoneSound(null) } }
            val host = target.host.split(',').first().trim()
            io.execute {
                val opened = runCatching { core.streamOpen(host, target.port, PhoneSoundShare.RATE, PhoneSoundShare.CHANNELS) }
                main.post {
                    if (opened.isFailure) {
                        endPhoneSound((opened.exceptionOrNull() as? NexusException)?.userMessage() ?: "The computer did not take the sound.")
                    } else if (!share.start(resultCode, data)) {
                        core.streamStop()
                        endPhoneSound("Android did not start the sound.")
                    } else {
                        phoneSound = share
                        if (muteWhileSending) mutePhone()
                        report(L.f("Sending to %@.", target.name))
                    }
                }
            }
        }
    }

    fun stopPhoneSound() {
        client?.streamStop()
        endPhoneSound(null)
        report("Stopped.")
    }

    private fun endPhoneSound(reason: String?) {
        phoneSound?.stop()
        phoneSound = null
        restoreVolume()
        if (!phoneSending) return
        phoneSending = false
        NexusForeground.projection = false
        if (!reason.isNullOrBlank() && reason != "stop") report(reason)
        foregroundChanged()
    }

    // Incoming

    fun receive(from: UUID, feature: String, json: String) {
        val sender = name(from)
        val kind = FeatureWire.envelope(json)?.kind.orEmpty()
        when (feature) {
            FeatureName.HANDOFF -> when (val arrival = if (allows(DevicePermission.Links, from)) HandoffIncoming.decode(json) else null) {
                is HandoffIncoming.Arrival.Link -> {
                    // A link is listed under Share › Links, not in the history of its device.
                    remember(HandoffRecord(sender, incoming = true, shown = arrival.url))
                    val intent = HandoffIncoming.open(arrival.url)
                    if (!(isActive() && runCatching { app.startActivity(intent) }.isSuccess)) {
                        notifyArrival(intent, L.f("Link from %@", sender), arrival.url)
                    }
                }
                is HandoffIncoming.Arrival.Text -> {
                    remember(HandoffRecord(sender, incoming = true, shown = arrival.text))
                    copyHandoffText(arrival.text)
                    addInbox(InboxItem(sender, InboxKind.Text(arrival.text), peerId = from, done = true))
                    report(L.f("Text from %@ is on the clipboard.", sender))
                }
                null -> Unit
            }
            FeatureName.CALLS -> {
                val dial = nexus.android.core.Calls.decode(json) ?: return
                if (PhoneDial.digits(dial.number) == null) return
                arrive(InboxItem(sender, InboxKind.Call(dial.number, dial.name), peerId = from), L.f("Call from %@", sender), listOfNotNull(dial.name, dial.number).joinToString(" · "))
            }
            FeatureName.MESSAGES -> {
                val compose = Messages.decode(json) ?: return
                arrive(InboxItem(sender, InboxKind.Message(compose), peerId = from), L.f("Message from %@", sender), MessageIntent.summary(compose))
            }
            FeatureName.REMOTE_INPUT -> if (from == trackpadPeer && (kind == "state" || kind == "error")) {
                val state = FeatureWire.parse(json) ?: return
                trackpadReady = kind == "state" && state.optBoolean("enabled")
                trackpadSpaces = trackpadReady && state.optBoolean("spaces")
                trackpadWindowSwitcher = trackpadReady && state.optBoolean("windowSwitcher")
                trackpadZoom = trackpadReady && state.optBoolean("magnify")
                trackpadError = when {
                    trackpadReady -> null
                    kind == "error" -> state.optString("reason")
                    else -> "Trackpad unavailable. Unlock the computer and enable Remote control in Nexus."
                }
                if (!trackpadReady) input?.release()
            }
            FeatureName.DEVICE_CONTROL, FeatureName.MEDIA_CONTROL -> when (kind) {
                "state" -> ControlState.decode(json)?.let { remoteStates = remoteStates + (from to it) }
                "error" -> FeatureWire.parse(json)?.optString("reason")?.takeIf { it.isNotBlank() }?.let {
                    remoteErrors = remoteErrors + (from to it)
                }
                "command", "state-request" -> deliver(FeatureWire.error(feature, null, "An Android phone is the remote. It is not controlled from a computer."), from)
            }
            FeatureName.PRESENCE -> if (presence.receive(json, from)) presenceTick++
            FeatureName.PHOTOS -> if (kind in setOf("list", "thumbs", "fetch")) photos.handle(json, kind, from, sharePhotos)
                else if (tabletClient && mobilePeers(feature).any { it.id == from }) phoneWorkspace.receiveData(from, feature, json)
            FeatureName.CONTACTS -> if (kind == "list") contacts.handle(json, from, shareContacts)
                else if (tabletClient && mobilePeers(feature).any { it.id == from }) phoneWorkspace.receiveData(from, feature, json)
            FeatureName.CALENDAR -> if (kind == "list") calendar.handle(json, from, shareCalendar)
                else if (tabletClient && mobilePeers(feature).any { it.id == from }) phoneWorkspace.receiveData(from, feature, json)
            FeatureName.QUIET_MODE -> quietReceived(json, kind, from)
            // Android sends its notifications; it does not show a computer's. A computer may answer one.
            FeatureName.NOTIFICATIONS -> if (kind == "reply") notificationReply(json, from)
                else if (devices().any { it.id == from && it.trust == TRUST_TRUSTED && it.platform.equals("android", true) }) receivePhoneNotification(from, sender, json)
            else -> Unit
        }
    }

    private fun receivePhoneNotification(from: UUID, sender: String, json: String) {
        if (!tabletClient || !allows(DevicePermission.Notifications, from)) return
        val body = FeatureWire.parse(json) ?: return
        val manager = app.getSystemService(NotificationManager::class.java) ?: return
        val tag = "phone-notification/$from/${body.optString("id")}"
        if (body.optString("kind") == "dismiss") manager.cancel(tag, 0)
        phoneWorkspace.receiveNotification(from, sender, json)?.let { notice ->
            if (copyNotificationCodes) notice.code?.let(::copyCode)
            if (!notificationBanners) return@let
            val channel = "nexus-phone-notifications"
            manager.createNotificationChannel(NotificationChannel(channel, L.t("Notifications"), NotificationManager.IMPORTANCE_HIGH))
            val intent = Intent(app, MainActivity::class.java).setAction(MainActivity.OPEN_PHONE_NOTIFICATIONS)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val open = PendingIntent.getActivity(app, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val notification = Notification.Builder(app, channel)
                .setSmallIcon(R.drawable.ic_stat_nexus)
                .setContentTitle(notice.code?.let { L.f("Code %@", it) } ?: notice.title)
                .setContentText(notice.body)
                .setSubText(notice.sender + " · " + notice.app)
                .setContentIntent(open)
                .setAutoCancel(true)
                .build()
            runCatching { manager.notify(tag, 0, notification) }
        }
    }

    private fun addInbox(item: InboxItem) {
        inbox = InboxRules.add(inbox, item)
    }

    /** What one device sent, newest first. */
    fun history(peer: UUID): List<InboxItem> = InboxRules.from(inbox, peer)

    /** New items nobody opened yet. With a device, only what that device sent. */
    fun unread(peer: UUID? = null): Int = InboxRules.unread(inbox, peer)

    /** Opening a device's history marks what it sent as looked at. */
    fun seen(peer: UUID) {
        val next = InboxRules.seen(inbox, peer)
        if (next !== inbox) inbox = next
    }

    fun clear(peer: UUID) {
        inbox = InboxRules.clear(inbox, peer)
    }

    /** The bell opened: nothing is new any more. */
    fun seenAll() {
        val next = InboxRules.seenAll(inbox)
        if (next !== inbox) inbox = next
    }

    fun clearAll() {
        inbox = emptyList()
    }

    private fun intentFor(kind: InboxKind): Intent? = when (kind) {
        is InboxKind.Call -> PhoneDial.intent(kind.number)
        is InboxKind.Message -> MessageIntent.of(kind.compose)
        is InboxKind.Text -> null
    }

    /** Does what an inbox item asks: open the dialer or Messages, or copy the text again. */
    fun act(item: InboxItem) {
        val kind = item.kind
        if (kind is InboxKind.Text) {
            app.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Nexus", kind.text))
            report("Copied.")
            return
        }
        val intent = intentFor(kind) ?: return
        if (runCatching { app.startActivity(intent) }.isSuccess) inbox = InboxRules.done(inbox, item.id)
    }

    /** A call or a message goes into that device's history. On screen it also opens right away; in the background a notification waits for a tap. */
    private fun arrive(item: InboxItem, title: String, text: String) {
        val intent = intentFor(item.kind) ?: return
        if (isActive() && runCatching { app.startActivity(intent) }.isSuccess) {
            addInbox(item.copy(done = true))
            return
        }
        addInbox(item)
        notifyArrival(intent, title, text)
    }

    /** The notification for what arrived while Nexus was off the screen. A tap opens it. */
    private fun notifyArrival(intent: Intent, title: String, text: String) {
        val manager = app.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(ARRIVALS, L.t("From computers"), NotificationManager.IMPORTANCE_HIGH))
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val id = (System.currentTimeMillis() and 0x7fffffff).toInt()
        val open = PendingIntent.getActivity(app, id, ArrivalActivity.intent(app, intent), flags)
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(app, ARRIVALS) else Notification.Builder(app)
        val notification = builder
            .setSmallIcon(R.drawable.ic_stat_nexus)
            .setContentTitle(title)
            .setContentText(text.ifBlank { L.t("Tap to open") })
            .setSubText(L.t("Tap to open"))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(id, notification) }
    }
}
