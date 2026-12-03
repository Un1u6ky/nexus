package nexus.android.appupdate

import android.os.Handler
import android.os.Looper
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import nexus.android.core.L
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note

/**
 * Settings, the card under About: the version, Check for updates, and Update. Nexus goes to the internet only from these two
 * buttons. [wouldInterrupt] is true while a transfer, the camera, or the microphone runs: Update asks first.
 */
@Composable
fun UpdateSection(currentVersion: String, wouldInterrupt: () -> Boolean) {
    val context = LocalContext.current
    val updater = remember { AppUpdater(context.applicationContext, currentVersion) }
    val main = remember { Handler(Looper.getMainLooper()) }
    var status by remember { mutableStateOf<String?>(null) }
    var offer by remember { mutableStateOf<UpdateOffer?>(null) }
    var busy by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf<Float?>(null) }
    var asking by remember { mutableStateOf(false) }

    DisposableEffect(Unit) {
        UpdateStatus.failed = { message -> main.post { status = message; busy = false; progress = null } }
        onDispose { UpdateStatus.failed = null }
    }

    fun check() {
        busy = true
        offer = null
        status = "Checking for updates…"
        Thread {
            val result = runCatching { updater.check() }
            main.post {
                busy = false
                result.onSuccess { found ->
                    offer = found
                    status = null
                }.onFailure { status = it.message ?: AppUpdater.BAD_LIST }
            }
        }.start()
    }

    fun install() {
        val found = offer ?: return
        if (!updater.mayInstall()) {
            status = AppUpdater.NOT_ALLOWED
            runCatching { context.startActivity(updater.installSettings()) }
            return
        }
        busy = true
        progress = 0f
        status = null
        Thread {
            val result = runCatching {
                AppUpdater.clear(context.cacheDir)
                val apk = updater.download(found) { value -> main.post { progress = value } }
                main.post { status = "Installing the update. Nexus will start again." }
                updater.install(apk)
            }
            main.post {
                result.onFailure {
                    busy = false
                    progress = null
                    status = it.message ?: AppUpdater.INSTALL_FAILED
                }
            }
        }.start()
    }

    val found = offer
    Group(1) {
        Column {
            ItemRow(
                title = L.f("Version %@", currentVersion),
                detail = when {
                    found == null -> null
                    !found.available -> L.t("You have the latest version.")
                    found.manual -> L.f("Version %@ is out. Install it by hand from %@", found.version, found.releaseUrl)
                    else -> L.f("Version %@ is available.", found.version)
                },
                icon = Icons.Filled.SystemUpdate,
            )
            // The button goes on its own line under the version: beside it, "Check for updates" leaves the title
            // too narrow and breaks it into syllables.
            Box(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 16.dp)) {
                if (found != null && found.available && !found.manual) {
                    Button(onClick = { if (wouldInterrupt()) asking = true else install() }, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                        Text(L.t("Update"))
                    }
                } else {
                    FilledTonalButton(onClick = { check() }, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                        Text(L.t("Check for updates"))
                    }
                }
            }
        }
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        progress?.let { LinearProgressIndicator(progress = { it }, modifier = Modifier.fillMaxWidth()) }
        status?.let { Text(L.t(it), style = MaterialTheme.typography.bodyMedium) }
        if (found != null && found.available && found.notes.isNotEmpty()) {
            Text(found.notes, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    Note(L.t("Nexus goes to the internet only when you press Check for updates or Update."))

    if (asking) {
        AlertDialog(
            onDismissRequest = { asking = false },
            title = { Text(L.t("Update now?")) },
            text = { Text(L.t("Nexus restarts to update. Transfers, screen sharing, and the phone camera and microphone stop.")) },
            confirmButton = { TextButton(onClick = { asking = false; install() }) { Text(L.t("Update")) } },
            dismissButton = { TextButton(onClick = { asking = false }) { Text(L.t("Cancel")) } },
        )
    }
}
