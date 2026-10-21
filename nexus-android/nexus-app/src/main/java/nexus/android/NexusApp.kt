package nexus.android

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import nexus.android.audio.AudioScreen
import nexus.android.camera.CameraScreen
import nexus.android.clipboard.ClipboardScreen
import nexus.android.core.TRUST_TRUSTED
import nexus.android.device.DeviceScreen
import nexus.android.files.FileTransferScreen
import nexus.android.find.FindScreen

private val areas = listOf(
    "File transfer",
    "Clipboard sync",
    "Remote camera",
    "Remote audio",
    "Find device",
    "Device",
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NexusApp(model: AppModel) {
    var menu by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        model.sendPicked(uris)
    }
    MaterialTheme(colorScheme = lightColorScheme()) {
        Box(Modifier.fillMaxSize()) {
            Scaffold(
                topBar = {
                    TopAppBar(
                        title = { Text("Nexus") },
                        navigationIcon = {
                            IconButton(onClick = { menu = true }) { Text("☰") }
                        },
                        actions = {
                            IconButton(onClick = { model.settingsOpen = true }) { Text("⚙") }
                        },
                    )
                },
            ) { padding ->
                Box(Modifier.padding(padding)) {
                    when (model.area) {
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
                        "Device" -> DeviceScreen(model.deviceName, model.localFacts, model.deviceCards)
                        else -> FileTransferScreen(
                            section = model.section,
                            onSection = { model.section = it },
                            devices = model.devices,
                            trusted = model.trusted,
                            logs = model.logs,
                            selectedId = model.selectedId,
                            onSelect = { model.selectedId = it },
                            transfers = model.transfers.values.toList(),
                            status = model.status,
                            startupError = model.startupError,
                            onSend = { picker.launch(arrayOf("*/*")) },
                            onRemoveTrust = model::removeTrust,
                            onBlock = model::block,
                            onCancel = model::cancel,
                            onDismiss = model::dismiss,
                        )
                    }
                }
            }
            if (menu) {
                Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.35f)).clickable { menu = false })
                Column(
                    Modifier
                        .width(280.dp)
                        .fillMaxHeight()
                        .background(Color.White)
                        .padding(top = 48.dp),
                ) {
                    Text("Nexus", modifier = Modifier.padding(20.dp), style = MaterialTheme.typography.titleLarge)
                    areas.forEach { name ->
                        Text(
                            name,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    model.select(name)
                                    menu = false
                                }
                                .background(if (model.area == name) Color(0x221B6B4A) else Color.Transparent)
                                .padding(horizontal = 20.dp, vertical = 14.dp),
                        )
                    }
                }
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
                    Text(model.savePath)
                    Text("Incoming files are saved here.")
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
    model.pairing?.let { prompt ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text("Pair with ${prompt.name}") },
            text = { Text(prompt.fingerprint) },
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
                                "Pair a computer in File transfer first."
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

private fun clipboardFooter(model: AppModel): String {
    if (!model.clipboardEnabled) return "Clipboard sync is off."
    val peers = model.clipboardPeers
    if (peers.isNotEmpty()) {
        return "Android does not read the clipboard in the background. Tap Paste to send what you copied to ${peers.joinToString(", ")}."
    }
    return if (model.devices.any { it.trust == TRUST_TRUSTED }) {
        "No trusted computer is on this network."
    } else {
        "Pair a computer in File transfer first."
    }
}
