package nexus.android

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.PhotoCamera
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.material3.Switch
import androidx.compose.foundation.layout.Row
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import nexus.android.audio.AudioScreen
import nexus.android.camera.CameraScreen
import nexus.android.clipboard.ClipboardScreen
import nexus.android.core.TRUST_TRUSTED
import nexus.android.device.DeviceScreen
import nexus.android.files.FileTransferScreen
import nexus.android.find.FindScreen

private val areas = listOf(
    "Confirm devices",
    "File transfer",
    "Clipboard sync",
    "Remote camera",
    "Remote audio",
    "Find device",
    "Device info",
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NexusApp(model: AppModel) {
    var menu by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        model.sendPicked(uris)
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { uris ->
        model.sendPicked(uris)
    }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) model.chooseSaveFolder(uri)
    }
    NexusTheme {
        Box(Modifier.fillMaxSize()) {
            Scaffold(
                topBar = {
                    TopAppBar(
                        title = { Text("Nexus") },
                        navigationIcon = {
                            IconButton(onClick = { menu = true }) {
                                Icon(Icons.Filled.Menu, contentDescription = "Menu")
                            }
                        },
                        actions = {
                            IconButton(onClick = { model.settingsOpen = true }) {
                                Icon(Icons.Filled.Settings, contentDescription = "Settings")
                            }
                        },
                    )
                },
            ) { padding ->
                Box(Modifier.padding(padding)) {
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
                        "Remote camera" -> CameraScreen(model.cameraDetail, model.cameraOn, model.cameraConnected, model::stopCamera)
                        "Remote audio" -> AudioScreen(model.audioDetail, model.microphoneOn, model.microphoneConnected, model::stopMicrophone)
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
            FeatureDrawer(open = menu, selected = model.area, onClose = { menu = false }) { name ->
                model.select(name)
                menu = false
            }
        }
    }
    if (model.settingsOpen) {
        AlertDialog(
            onDismissRequest = { model.settingsOpen = false },
            title = { Text("Settings") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("This phone")
                    TextField(value = model.nameDraft, onValueChange = { model.nameDraft = it }, label = { Text("Name") })
                    Text("Save folder")
                    Text(model.saveFolderLabel)
                    TextButton(onClick = { folder.launch(model.downloadsLocation()) }) { Text("Choose folder") }
                    Text("Incoming files are saved here.")
                    BackgroundSettings(model)
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    model.renameDevice(model.nameDraft)
                    model.settingsOpen = false
                }) { Text("Save name") }
            },
            dismissButton = { TextButton(onClick = { model.settingsOpen = false }) { Text("Done") } },
        )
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
                                "Confirm a device on the Confirm devices page first."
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

@Composable
private fun FeatureDrawer(open: Boolean, selected: String, onClose: () -> Unit, onSelect: (String) -> Unit) {
    val progress by animateFloatAsState(
        targetValue = if (open) 1f else 0f,
        animationSpec = spring(dampingRatio = 0.86f, stiffness = Spring.StiffnessMediumLow),
        label = "menu",
    )
    if (progress == 0f) return
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val width = maxWidth * 0.55f
        Box(
            Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.35f * progress))
                .clickable(onClick = onClose),
        )
        Column(
            Modifier
                .offset(x = width * (progress - 1f))
                .width(width)
                .fillMaxHeight()
                .background(MaterialTheme.colorScheme.surface)
                .padding(top = 48.dp),
        ) {
            Text("Nexus", modifier = Modifier.padding(horizontal = 28.dp, vertical = 16.dp), style = MaterialTheme.typography.titleLarge)
            areas.forEach { name ->
                NavigationDrawerItem(
                    label = { Text(name) },
                    selected = selected == name,
                    onClick = { onSelect(name) },
                    icon = { Icon(areaIcon(name), contentDescription = null) },
                    modifier = Modifier.padding(horizontal = 12.dp),
                )
            }
        }
    }
}

private fun areaIcon(name: String): ImageVector = when (name) {
    "Confirm devices" -> Icons.Filled.VerifiedUser
    "Device info" -> Icons.Filled.Info
    "File transfer" -> Icons.Filled.SwapHoriz
    "Clipboard sync" -> Icons.Filled.ContentPaste
    "Remote camera" -> Icons.Filled.PhotoCamera
    "Remote audio" -> Icons.Filled.Mic
    "Find device" -> Icons.Filled.VolumeUp
    else -> Icons.Filled.Smartphone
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
        "Confirm a device on the Confirm devices page first."
    }
}
