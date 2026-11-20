package nexus.android

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.DoNotDisturbOn
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Contacts
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material.icons.filled.SettingsRemote
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberTopAppBarState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import nexus.android.audio.AudioScreen
import nexus.android.camera.CameraScreen
import nexus.android.clipboard.ClipboardScreen
import nexus.android.core.FeatureName
import nexus.android.core.L
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TrustedDevice
import nexus.android.device.DeviceScreen
import nexus.android.files.DeviceLines
import nexus.android.files.FileTransferScreen
import nexus.android.files.platformIcon
import nexus.android.find.findItems
import nexus.android.find.findPlayingItem
import nexus.android.handoff.HandoffScreen
import nexus.android.notifications.InboxScreen
import nexus.android.notifications.NotificationRelay
import nexus.android.presence.PhonePresence
import nexus.android.remote.RemoteScreen
import nexus.android.sound.ComputerSoundCard
import nexus.android.sound.PhoneSoundCard
import nexus.android.sound.PhoneSoundShare
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle
import nexus.android.ui.ToggleRow

/** The tabs at the bottom of the screen. Share holds Files, Clipboard, and Links. The area names stay English: they are keys. What a computer sent is the history of that device, on Devices. */
private enum class Tab(val label: String, val icon: ImageVector, val area: String) {
    Devices("Devices", Icons.Filled.VerifiedUser, "Confirm devices"),
    Share("Share", Icons.Filled.SwapHoriz, "File transfer"),
    Media("Media", Icons.Filled.Videocam, "Remote camera"),
    Remote("Remote", Icons.Filled.SettingsRemote, "Device control"),
}

private fun tabOf(area: String): Tab = when (area) {
    "File transfer", "Clipboard sync", "Activity handoff" -> Tab.Share
    "Remote camera", "Remote audio" -> Tab.Media
    "Device control" -> Tab.Remote
    else -> Tab.Devices
}

/** The parts of the Share tab: the shown name and the area it opens. */
private val shareParts = listOf("Files" to "File transfer", "Clipboard" to "Clipboard sync", "Links" to "Activity handoff")

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NexusApp(model: AppModel) {
    val context = LocalContext.current
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        model.sendPicked(uris)
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { uris ->
        model.sendPicked(uris)
    }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) model.chooseSaveFolder(uri)
    }
    val consent = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val data = result.data
        if (result.resultCode == Activity.RESULT_OK && data != null) model.hub.startPhoneSound(result.resultCode, data)
    }
    val tab = tabOf(model.area)
    val info = model.area == "Device info"
    val waiting = model.nearby.count { it.trust != TRUST_TRUSTED && it.trust != TRUST_BLOCKED }
    var historyOf by remember { mutableStateOf<TrustedDevice?>(null) }
    BackHandler(enabled = info) { model.select("Confirm devices") }
    NexusTheme {
        // The whole window draws again when the language changes in Settings.
        key(model.language) {
            val scroll = key(model.area) { TopAppBarDefaults.pinnedScrollBehavior(rememberTopAppBarState()) }
            Scaffold(
                modifier = Modifier.nestedScroll(scroll.nestedScrollConnection),
                topBar = {
                    // A compact bar with a big title: the tab content starts right under the status bar.
                    TopAppBar(
                        title = { Text(if (info) L.t("Device info") else L.t(tab.label), style = MaterialTheme.typography.headlineMedium) },
                        navigationIcon = {
                            if (info) {
                                IconButton(onClick = { model.select("Confirm devices") }) {
                                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = L.t("Back"))
                                }
                            }
                        },
                        actions = {
                            if (tab == Tab.Devices && !info) {
                                IconButton(onClick = { model.select("Device info") }) {
                                    Icon(Icons.Outlined.Info, contentDescription = L.t("Device info"))
                                }
                            }
                            IconButton(onClick = { model.settingsOpen = true }) {
                                Icon(Icons.Outlined.Settings, contentDescription = L.t("Settings"))
                            }
                        },
                        scrollBehavior = scroll,
                    )
                },
                bottomBar = {
                    NavigationBar {
                        Tab.entries.forEach { item ->
                            NavigationBarItem(
                                selected = tab == item,
                                onClick = { if (tab != item || info) model.select(item.area) },
                                icon = {
                                    val count = if (item == Tab.Devices) waiting + model.hub.unread() else 0
                                    if (count > 0) {
                                        BadgedBox(badge = { Badge { Text("$count") } }) {
                                            Icon(item.icon, contentDescription = null)
                                        }
                                    } else {
                                        Icon(item.icon, contentDescription = null)
                                    }
                                },
                                label = { Text(L.t(item.label), maxLines = 1) },
                            )
                        }
                    }
                },
            ) { padding ->
                Box(Modifier.padding(padding).fillMaxSize()) {
                    AnimatedContent(
                        targetState = if (tab == Tab.Share) "Share" else model.area,
                        transitionSpec = { fadeIn() togetherWith fadeOut() },
                        label = "tab",
                    ) { shown ->
                        when (shown) {
                            "Share" -> SharePage(model, onSend = { picker.launch(arrayOf("*/*")) }, onSendPhotos = {
                                photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                            })
                            "Confirm devices", "Find device" -> nexus.android.files.DevicesScreen(
                                devices = model.nearby,
                                trusted = model.trusted,
                                status = model.status,
                                trusting = model.trusting,
                                onTrust = model::trust,
                                onRemove = model::removeTrust,
                                onBlock = model::block,
                                presence = { id -> model.hub.presenceOf(id)?.let(PhonePresence::label) },
                                unread = { id -> model.hub.unread(id) },
                                onHistory = { historyOf = it },
                                top = { findPlayingItem(model.findPlaying, model::stopLocalFind) },
                                afterConfirmed = { findItems(model.findPeers, model::playFind, model::stopRemoteFind) },
                            )
                            "Remote camera", "Remote audio" -> MediaPage(model, onPhoneSound = { consent.launch(PhoneSoundShare.consent(context)) })
                            "Device control" -> RemoteScreen(
                                computers = model.hub.remotePeers(),
                                selection = model.hub.remoteSelection,
                                onSelect = { model.hub.remoteSelection = it; model.hub.refreshRemote() },
                                state = model.hub.remoteState(),
                                error = model.hub.remoteError,
                                command = { feature, action, value -> model.hub.command(feature, action, value) },
                                refresh = model.hub::refreshRemote,
                            )
                            "Device info" -> DeviceScreen(model.deviceName, model.localFacts, model.deviceCards)
                            else -> Unit
                        }
                    }
                }
            }
            if (model.settingsOpen) {
                SettingsSheet(model, onChooseFolder = { folder.launch(model.downloadsLocation()) })
            }
            historyOf?.let { device ->
                DeviceHistorySheet(device, model) { historyOf = null }
            }
            Dialogs(model)
        }
    }
}

@Composable
private fun SharePage(model: AppModel, onSend: () -> Unit, onSendPhotos: () -> Unit) {
    // A sideways swipe moves between Files, Clipboard, and Links, as the buttons at the top do.
    val shown = shareParts.indexOfFirst { it.second == model.area }.coerceAtLeast(0)
    val pager = rememberPagerState(initialPage = shown) { shareParts.size }
    LaunchedEffect(shown) {
        if (pager.currentPage != shown) pager.animateScrollToPage(shown)
    }
    LaunchedEffect(pager) {
        snapshotFlow { pager.settledPage }.collect { page ->
            val area = shareParts[page].second
            if (model.area != area) model.select(area)
        }
    }
    Column(Modifier.fillMaxSize()) {
        SingleChoiceSegmentedButtonRow(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp),
        ) {
            shareParts.forEachIndexed { index, (label, area) ->
                SegmentedButton(
                    // The page the pager is heading to, not the one it settles on: the bar moves with the swipe, as on the iPhone.
                    selected = pager.targetPage == index,
                    onClick = { model.select(area) },
                    shape = SegmentedButtonDefaults.itemShape(index, shareParts.size),
                    icon = {},
                ) { Text(L.t(label), maxLines = 1) }
            }
        }
        HorizontalPager(state = pager, modifier = Modifier.weight(1f), beyondViewportPageCount = 1) { page ->
            when (shareParts[page].second) {
                "Clipboard sync" -> ClipboardScreen(
                    enabled = model.clipboardEnabled,
                    onEnabled = { model.clipboardEnabled = it },
                    peerNames = model.clipboardPeers,
                    status = model.status,
                    history = model.clipboardHistory,
                    footer = clipboardFooter(model),
                    onPaste = model::pasteClipboard,
                    onCopy = model::copyHistory,
                )
                "Activity handoff" -> HandoffScreen(
                    computers = model.hub.handoffPeers(),
                    history = model.hub.handoffHistory,
                    draft = model.hub.handoffDraft,
                    onDraft = { model.hub.handoffDraft = it },
                    status = model.status,
                    onPaste = model.hub::pasteDraft,
                    onSend = model.hub::sendHandoff,
                )
                else -> FileTransferScreen(
                    section = model.section,
                    onSection = { model.section = it },
                    logs = model.logs,
                    devices = model.nearby,
                    selectedId = model.selectedId,
                    onSelect = { model.selectedId = it },
                    transfers = model.transfers.values.toList(),
                    status = model.status,
                    startupError = model.startupError,
                    bluetoothNote = model.bluetoothNote,
                    onSend = onSend,
                    onSendPhotos = onSendPhotos,
                    onCancel = model::cancel,
                    onDismiss = model::dismiss,
                    onOpen = model::openSaved,
                )
            }
        }
    }
}

@Composable
private fun MediaPage(model: AppModel, onPhoneSound: () -> Unit) {
    val hub = model.hub
    Page {
        item { SectionTitle(L.t("From a computer")) }
        item { CameraScreen(model.cameraDetail, model.cameraOn, model.cameraConnected, model::stopCamera) }
        item { AudioScreen(model.audioDetail, model.microphoneOn, model.microphoneConnected, model::stopMicrophone) }
        item { Note(L.t("A Mac, a Windows PC, or a Linux computer turns these on.")) }
        item { SectionTitle(L.t("Sound")) }
        item { ComputerSoundCard(hub.soundPlaying, hub.soundSource, hub.soundDetail, hub::stopSound) }
        item {
            PhoneSoundCard(
                supported = PhoneSoundShare.supported,
                sending = hub.phoneSending,
                computers = hub.soundPeers(),
                target = hub.soundTarget,
                onTarget = hub::chooseSoundTarget,
                muteWhileSending = hub.muteWhileSending,
                onMute = hub::changeMuteWhileSending,
                onStart = onPhoneSound,
                onStop = hub::stopPhoneSound,
            )
        }
    }
}

/** The six pairing digits, large enough to read next to the other screen. */
@Composable
private fun PairingCodeText(code: String) {
    Text(code, style = MaterialTheme.typography.displaySmall, fontFamily = FontFamily.Monospace)
}

@Composable
private fun Dialogs(model: AppModel) {
    model.pairing?.takeIf { !model.confirming }?.let { prompt ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(L.f("Pair with %@", prompt.name)) },
            text = {
                Column {
                    if (prompt.code.isNotEmpty()) {
                        PairingCodeText(prompt.code)
                        Text(L.f("%@ shows a code too. Accept only if both codes match: another device on this network can take the same name.", prompt.name))
                    }
                    Text(prompt.fingerprint.take(16), style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
                    Text(L.t("Accept asks for this phone's fingerprint, face, or passcode."))
                }
            },
            confirmButton = { TextButton(onClick = model::allowPairing) { Text(L.t("Accept")) } },
            dismissButton = { TextButton(onClick = model::rejectPairing) { Text(L.t("Decline")) } },
        )
    }
    model.pairingCode?.takeIf { model.pairing == null }?.let { notice ->
        AlertDialog(
            onDismissRequest = model::closePairingCode,
            title = { Text(L.f("Pairing with %@", notice.name)) },
            text = {
                Column {
                    PairingCodeText(notice.code)
                    Text(L.f("Check that %@ shows the same code, then allow it there. If the codes differ, reject it there: another device is answering in its place.", notice.name))
                }
            },
            confirmButton = { TextButton(onClick = model::closePairingCode) { Text(L.t("Close")) } },
        )
    }
    model.incoming?.let { offer ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(L.t("Incoming file")) },
            text = { Text(L.f("%@ wants to send %@.", offer.peer, offer.name)) },
            confirmButton = { TextButton(onClick = model::acceptIncoming) { Text(L.t("Accept")) } },
            dismissButton = { TextButton(onClick = model::declineIncoming) { Text(L.t("Decline")) } },
        )
    }
    if (model.shareOpen) {
        AlertDialog(
            onDismissRequest = model::dismissShare,
            title = { Text(L.t("Send to")) },
            text = {
                Column {
                    if (model.shareDevices.isEmpty()) {
                        Text(
                            if (model.devices.any { it.trust == TRUST_TRUSTED }) {
                                L.t("No trusted computer is on this network.")
                            } else {
                                L.t("Confirm a device on the Devices tab first.")
                            },
                        )
                    } else {
                        model.shareDevices.forEach { device ->
                            ItemRow(
                                title = device.name,
                                detail = DeviceLines.send(device).joinToString(" · ") { L.t(it) },
                                icon = platformIcon(device.platform),
                                online = device.online,
                                onClick = { model.sendShared(device.id) },
                            )
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = model::dismissShare) { Text(L.t("Cancel")) } },
        )
    }
}

/** What one confirmed device sent, in a sheet. Opening it marks those items as looked at. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DeviceHistorySheet(device: TrustedDevice, model: AppModel, onDismiss: () -> Unit) {
    val items = model.hub.history(device.id)
    LaunchedEffect(device.id, model.hub.inbox) { model.hub.seen(device.id) }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(device.name, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(horizontal = 24.dp))
            InboxScreen(items, model.hub::act) { model.hub.clear(device.id) }
        }
    }
}

/** Settings slide up from the bottom: the phone name, the language, sharing, the save folder, and background work. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsSheet(model: AppModel, onChooseFolder: () -> Unit) {
    val context = LocalContext.current
    val hub = model.hub
    var asking by remember { mutableStateOf<String?>(null) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        asking?.let { feature -> hub.setShare(feature, hub.allowed(feature)) }
        asking = null
    }
    fun toggle(feature: String, on: Boolean) {
        if (!on || hub.allowed(feature)) {
            hub.setShare(feature, on)
            return
        }
        if (feature == FeatureName.NOTIFICATIONS) {
            hub.setShare(feature, true)
            runCatching { context.startActivity(NotificationRelay.settings(context)) }
            return
        }
        asking = feature
        permission.launch(hub.permissions(feature))
    }
    ModalBottomSheet(onDismissRequest = { model.settingsOpen = false }) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(start = 16.dp, end = 16.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(L.t("Settings"), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(horizontal = 8.dp))
            SectionTitle(L.t("This phone"))
            Group(1) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = model.nameDraft,
                        onValueChange = { model.nameDraft = it },
                        label = { Text(L.t("Name")) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    FilledTonalButton(onClick = { model.renameDevice(model.nameDraft) }, enabled = model.nameDraft.isNotBlank()) { Text(L.t("Save name")) }
                }
            }
            SectionTitle(L.t("Language"))
            val choices = listOf(L.SYSTEM to L.t("System"), L.ENGLISH to "English", L.RUSSIAN to "Русский")
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                choices.forEachIndexed { index, (value, label) ->
                    SegmentedButton(
                        selected = model.languageChoice == value,
                        onClick = { model.chooseLanguage(value) },
                        shape = SegmentedButtonDefaults.itemShape(index, choices.size),
                    ) { Text(label, maxLines = 1) }
                }
            }
            SectionTitle(L.t("Share from this phone"))
            val notificationsAllowed = NotificationRelay.granted(context)
            Group(4) { index ->
                when (index) {
                    0 -> ToggleRow(L.t("Photos"), L.t("Computers can browse and copy photos and videos."), hub.sharePhotos, icon = Icons.Filled.Photo) { toggle(FeatureName.PHOTOS, it) }
                    1 -> ToggleRow(L.t("Contacts"), L.t("Computers can read names, numbers, and email addresses."), hub.shareContacts, icon = Icons.Filled.Contacts) { toggle(FeatureName.CONTACTS, it) }
                    2 -> ToggleRow(L.t("Calendar"), L.t("Computers can read events for the next weeks."), hub.shareCalendar, icon = Icons.Filled.CalendarMonth) { toggle(FeatureName.CALENDAR, it) }
                    else -> ToggleRow(
                        L.t("Notifications"),
                        if (hub.shareNotifications && !notificationsAllowed) L.t("Allow notification access for Nexus in Android settings.") else L.t("Notifications from this phone show on trusted computers."),
                        hub.shareNotifications,
                        icon = Icons.Filled.Notifications,
                    ) { toggle(FeatureName.NOTIFICATIONS, it) }
                }
            }
            if (hub.shareNotifications && !notificationsAllowed) {
                TextButton(onClick = { runCatching { context.startActivity(NotificationRelay.settings(context)) } }) { Text(L.t("Open notification access")) }
            }
            Note(L.t("Sharing works while Nexus runs. Computers ask only while you allow it here."))
            SectionTitle(L.t("Quiet mode"))
            val quietAllowed = hub.quietAllowed()
            Group(1) {
                ToggleRow(
                    L.t("Do Not Disturb with computers"),
                    if (hub.shareQuiet && !quietAllowed) L.t("Allow Do Not Disturb access for Nexus in Android settings.") else L.t("Do Not Disturb turns on and off together on this phone and on a trusted Linux computer."),
                    hub.shareQuiet,
                    icon = Icons.Filled.DoNotDisturbOn,
                ) { on ->
                    hub.changeShareQuiet(on)
                    if (on && !hub.quietAllowed()) runCatching { context.startActivity(hub.quietSettings()) }
                }
            }
            if (hub.shareQuiet && !quietAllowed) {
                TextButton(onClick = { runCatching { context.startActivity(hub.quietSettings()) } }) { Text(L.t("Open Do Not Disturb access")) }
            }
            SectionTitle(L.t("Save folder"))
            Group(1) {
                ItemRow(
                    title = L.t(model.saveFolderLabel),
                    detail = L.t("Incoming files are saved here."),
                    trailing = { FilledTonalButton(onClick = onChooseFolder) { Text(L.t("Choose folder")) } },
                )
            }
            SectionTitle(L.t("Background"))
            BackgroundSettings(model)
            SectionTitle(L.t("Feedback"))
            FeedbackSettings()
            if (BuildConfig.SHOW_DONATE) {
                SectionTitle(L.t("About"))
                AboutSettings()
            }
            val version = remember {
                runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "?"
            }
            Text(
                L.f("Version %@", version),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.fillMaxWidth().padding(top = 16.dp),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
        }
    }
}

private const val BOOSTY_URL = "https://boosty.to/un1u6ky/donate"
private const val TRIBUTE_URL = "https://web.tribute.tg/d/UwQ"

/** Settings › About: the two donation pages in the browser. When nothing opens, the link is shown to copy by hand. */
@Composable
private fun AboutSettings() {
    val context = LocalContext.current
    var failed by remember { mutableStateOf<String?>(null) }
    val open = { url: String ->
        failed = if (runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(url))) }.isSuccess) null else url
    }
    Group(2) { index ->
        when (index) {
            0 -> ItemRow(title = "Boosty", detail = L.t("Support Nexus"), icon = Icons.Filled.Favorite, onClick = { open(BOOSTY_URL) })
            else -> ItemRow(title = "Tribute", detail = L.t("Support Nexus"), icon = Icons.Filled.Favorite, onClick = { open(TRIBUTE_URL) })
        }
    }
    Note(failed?.let { L.f("Couldn't open the page. The link is %@", it) } ?: L.t("Nexus is free. If it helps you, you can support its development."))
}

private const val FEEDBACK_ADDRESS = "nexus_app_feedback@proton.me"

/** Settings › Feedback: a mail to the Nexus address, or the address on the clipboard. */
@Composable
private fun FeedbackSettings() {
    val context = LocalContext.current
    Group(2) { index ->
        when (index) {
            0 -> ItemRow(
                title = L.t("Write an email"),
                detail = FEEDBACK_ADDRESS,
                icon = Icons.Filled.Email,
                onClick = {
                    val version = runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() ?: "?"
                    val body = "\n\n—\nNexus $version, Android ${android.os.Build.VERSION.RELEASE}, ${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}"
                    val uri = android.net.Uri.parse(
                        "mailto:$FEEDBACK_ADDRESS?subject=" + android.net.Uri.encode("Nexus feedback (Android)") + "&body=" + android.net.Uri.encode(body),
                    )
                    runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_SENDTO, uri)) }
                        .onFailure { android.widget.Toast.makeText(context, L.t("No mail app on this phone. Copy the address instead."), android.widget.Toast.LENGTH_LONG).show() }
                },
            )
            else -> ItemRow(
                title = L.t("Copy address"),
                icon = Icons.Filled.ContentCopy,
                onClick = {
                    context.getSystemService(android.content.ClipboardManager::class.java)
                        ?.setPrimaryClip(android.content.ClipData.newPlainText("Nexus", FEEDBACK_ADDRESS))
                    android.widget.Toast.makeText(context, L.t("Address copied"), android.widget.Toast.LENGTH_SHORT).show()
                },
            )
        }
    }
    Note(L.t("Found a bug or have an idea? Write to us. Say which devices you use and what happened."))
}

@Composable
private fun BackgroundSettings(model: AppModel) {
    val context = LocalContext.current
    Group(1) {
        ToggleRow(
            L.t("Keep running in the background"),
            if (model.background) {
                L.t("Files, the clipboard from computers, and Find device keep working off screen. A notification stays in the shade, with Send clipboard.")
            } else {
                L.t("Off screen, Nexus stops five minutes after you leave it.")
            },
            model.background,
        ) { model.changeBackground(it) }
    }
    if (model.background && !BackgroundWork.unrestricted(context)) {
        TextButton(onClick = { BackgroundWork.askUnrestricted(context) }) { Text(L.t("Allow background work")) }
    }
    if (model.background && BackgroundWork.xiaomi()) {
        Note(L.t("On Xiaomi, Redmi, and POCO also turn on Autostart and set Battery saver to No restrictions for Nexus."))
        TextButton(onClick = { BackgroundWork.openAppSettings(context) }) { Text(L.t("Open app settings")) }
    }
}

private fun clipboardFooter(model: AppModel): String {
    if (!model.clipboardEnabled) return L.t("Clipboard sync is off.")
    val peers = model.clipboardPeers
    if (peers.isNotEmpty()) {
        return L.f(
            "Android does not read the clipboard in the background. Tap Paste, or Send clipboard in the Nexus notification, to send what you copied to %@.",
            peers.joinToString(", "),
        )
    }
    return if (model.devices.any { it.trust == TRUST_TRUSTED }) {
        L.t("No trusted computer is on this network.")
    } else {
        L.t("Confirm a device on the Devices tab first.")
    }
}
