package nexus.android

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.SwapVert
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
import androidx.compose.material3.LargeTopAppBar
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberTopAppBarState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.unit.dp
import nexus.android.audio.AudioScreen
import nexus.android.camera.CameraScreen
import nexus.android.clipboard.ClipboardScreen
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.device.DeviceScreen
import nexus.android.files.FileTransferScreen
import nexus.android.find.FindScreen

/** The tabs at the bottom of the screen. Each one shows one page, Media shows two. */
private enum class Tab(val label: String, val title: String, val icon: ImageVector, val area: String) {
    Devices("Devices", "Devices", Icons.Filled.VerifiedUser, "Confirm devices"),
    Files("Files", "Files", Icons.Filled.SwapVert, "File transfer"),
    Clipboard("Clipboard", "Clipboard", Icons.Filled.ContentPaste, "Clipboard sync"),
    Media("Media", "Camera & Mic", Icons.Filled.Videocam, "Remote camera"),
    Find("Find", "Find", Icons.AutoMirrored.Filled.VolumeUp, "Find device"),
}

private fun tabOf(area: String): Tab = when (area) {
    "File transfer" -> Tab.Files
    "Clipboard sync" -> Tab.Clipboard
    "Remote camera", "Remote audio" -> Tab.Media
    "Find device" -> Tab.Find
    else -> Tab.Devices
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NexusApp(model: AppModel) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        model.sendPicked(uris)
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { uris ->
        model.sendPicked(uris)
    }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) model.chooseSaveFolder(uri)
    }
    val tab = tabOf(model.area)
    val info = model.area == "Device info"
    val waiting = model.nearby.count { it.trust != TRUST_TRUSTED && it.trust != TRUST_BLOCKED }
    BackHandler(enabled = info) { model.select("Confirm devices") }
    NexusTheme {
        val scroll = key(model.area) { TopAppBarDefaults.exitUntilCollapsedScrollBehavior(rememberTopAppBarState()) }
        Scaffold(
            modifier = Modifier.nestedScroll(scroll.nestedScrollConnection),
            topBar = {
                LargeTopAppBar(
                    title = { Text(if (info) "Device info" else tab.title) },
                    navigationIcon = {
                        if (info) {
                            IconButton(onClick = { model.select("Confirm devices") }) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                            }
                        }
                    },
                    actions = {
                        if (tab == Tab.Devices && !info) {
                            IconButton(onClick = { model.select("Device info") }) {
                                Icon(Icons.Outlined.Info, contentDescription = "Device info")
                            }
                        }
                        IconButton(onClick = { model.settingsOpen = true }) {
                            Icon(Icons.Outlined.Settings, contentDescription = "Settings")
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
                                if (item == Tab.Devices && waiting > 0) {
                                    BadgedBox(badge = { Badge { Text("$waiting") } }) {
                                        Icon(item.icon, contentDescription = null)
                                    }
                                } else {
                                    Icon(item.icon, contentDescription = null)
                                }
                            },
                            label = { Text(item.label, maxLines = 1) },
                        )
                    }
                }
            },
        ) { padding ->
            Box(Modifier.padding(padding).fillMaxSize()) {
                when (model.area) {
                    "Confirm devices" -> nexus.android.files.DevicesScreen(
                        devices = model.nearby,
                        trusted = model.trusted,
                        status = model.status,
                        trusting = model.trusting,
                        onTrust = model::trust,
                        onRemove = model::removeTrust,
                        onBlock = model::block,
                    )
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
                    "Remote camera", "Remote audio" -> Column(
                        Modifier
                            .fillMaxSize()
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        CameraScreen(model.cameraDetail, model.cameraOn, model.cameraConnected, model::stopCamera)
                        AudioScreen(model.audioDetail, model.microphoneOn, model.microphoneConnected, model::stopMicrophone)
                        Text(
                            "A Mac, a Windows PC, or a Linux computer turns these on. Keep Nexus on screen while they run.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.padding(horizontal = 4.dp),
                        )
                    }
                    "Find device" -> FindScreen(model.findPeers, model.findPlaying, model::playFind, model::stopRemoteFind, model::stopLocalFind)
                    "Device info" -> DeviceScreen(model.deviceName, model.localFacts, model.deviceCards)
                    else -> FileTransferScreen(
                        section = model.section,
                        onSection = { model.section = it },
                        devices = model.nearby,
                        logs = model.logs,
                        selectedId = model.selectedId,
                        onSelect = { model.selectedId = it },
                        transfers = model.transfers.values.toList(),
                        status = model.status,
                        startupError = model.startupError,
                        bluetoothNote = model.bluetoothNote,
                        onSend = { picker.launch(arrayOf("*/*")) },
                        onSendPhotos = {
                            photos.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                        },
                        onCancel = model::cancel,
                        onDismiss = model::dismiss,
                        onOpen = model::openSaved,
                    )
                }
            }
        }
        if (model.settingsOpen) {
            SettingsSheet(model, onChooseFolder = { folder.launch(model.downloadsLocation()) })
        }
        model.pairing?.takeIf { !model.confirming }?.let { prompt ->
            AlertDialog(
                onDismissRequest = {},
                title = { Text("Pair with ${prompt.name}") },
                text = { Text("${prompt.fingerprint}\n\nAccept asks for this phone's fingerprint, face, or passcode.") },
                confirmButton = { TextButton(onClick = model::allowPairing) { Text("Accept") } },
                dismissButton = { TextButton(onClick = model::rejectPairing) { Text("Decline") } },
            )
        }
        model.incoming?.let { offer ->
            AlertDialog(
                onDismissRequest = {},
                title = { Text("Incoming file") },
                text = { Text("${offer.peer} wants to send ${offer.name}.") },
                confirmButton = { TextButton(onClick = model::acceptIncoming) { Text("Accept") } },
                dismissButton = { TextButton(onClick = model::declineIncoming) { Text("Decline") } },
            )
        }
        if (model.shareOpen) {
            AlertDialog(
                onDismissRequest = model::dismissShare,
                title = { Text("Send to") },
                text = {
                    Column {
                        if (model.shareDevices.isEmpty()) {
                            Text(
                                if (model.devices.any { it.trust == TRUST_TRUSTED }) {
                                    "No trusted computer is on this network."
                                } else {
                                    "Confirm a device on the Devices tab first."
                                },
                            )
                        } else {
                            model.shareDevices.forEach { device ->
                                TextButton(onClick = { model.sendShared(device.id) }) { Text(device.name) }
                            }
                        }
                    }
                },
                confirmButton = {},
                dismissButton = { TextButton(onClick = model::dismissShare) { Text("Cancel") } },
            )
        }
    }
}

/** Settings slide up from the bottom: the phone name, the save folder, and background work. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsSheet(model: AppModel, onChooseFolder: () -> Unit) {
    ModalBottomSheet(onDismissRequest = { model.settingsOpen = false }) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(start = 24.dp, end = 24.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Settings", style = MaterialTheme.typography.headlineSmall)
            SettingsGroup("This phone") {
                OutlinedTextField(
                    value = model.nameDraft,
                    onValueChange = { model.nameDraft = it },
                    label = { Text("Name") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                FilledTonalButton(
                    onClick = { model.renameDevice(model.nameDraft) },
                    enabled = model.nameDraft.isNotBlank(),
                ) { Text("Save name") }
            }
            SettingsGroup("Save folder") {
                Text(model.saveFolderLabel, style = MaterialTheme.typography.bodyLarge)
                Text("Incoming files are saved here.", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                FilledTonalButton(onClick = onChooseFolder) { Text("Choose folder") }
            }
            SettingsGroup("Background") {
                BackgroundSettings(model)
            }
        }
    }
}

@Composable
private fun SettingsGroup(title: String, content: @Composable () -> Unit) {
    Text(title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(top = 8.dp))
    Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            content()
        }
    }
}

@Composable
private fun BackgroundSettings(model: AppModel) {
    val context = androidx.compose.ui.platform.LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Keep running in the background", modifier = Modifier.weight(1f))
        Switch(checked = model.background, onCheckedChange = { model.changeBackground(it) })
    }
    Text(
        if (model.background) {
            "Files, the clipboard from computers, and Find device keep working off screen. A notification stays in the shade, with Send clipboard."
        } else {
            "Off screen, Nexus stops five minutes after you leave it."
        },
    )
    if (model.background && !BackgroundWork.unrestricted(context)) {
        TextButton(onClick = { BackgroundWork.askUnrestricted(context) }) { Text("Allow background work") }
    }
    if (model.background && BackgroundWork.xiaomi()) {
        Text("On Xiaomi, Redmi, and POCO also turn on Autostart and set Battery saver to No restrictions for Nexus.")
        TextButton(onClick = { BackgroundWork.openAppSettings(context) }) { Text("Open app settings") }
    }
}

private fun clipboardFooter(model: AppModel): String {
    if (!model.clipboardEnabled) return "Clipboard sync is off."
    val peers = model.clipboardPeers
    if (peers.isNotEmpty()) {
        return "Android does not read the clipboard in the background. Tap Paste, or Send clipboard in the Nexus notification, to send what you copied to ${peers.joinToString(", ")}."
    }
    return if (model.devices.any { it.trust == TRUST_TRUSTED }) {
        "No trusted computer is on this network."
    } else {
        "Confirm a device on the Devices tab first."
    }
}
