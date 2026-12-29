package nexus.android

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import java.util.UUID
import nexus.android.core.L
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_TRUSTED
import nexus.android.display.screenPixels

/** Computers that can be asked to share a screen or offer a display without a shared network. */
internal fun displayDirectCandidates(devices: List<NexusDevice>, only: UUID?): List<NexusDevice> =
    devices.filter {
        it.trust == TRUST_TRUSTED && it.online && it.bluetooth && !it.lan && !it.direct &&
            it.platform in setOf("macos", "windows", "linux") && (only == null || it.id == only)
    }.sortedBy { it.name.lowercase() }

/**
 * The Nexus Direct part of a Display card. It starts the connection for the
 * computer the user picked, then uses that computer's monitor as soon as its
 * answer arrives from the direct address. Leaving the card drops the wait.
 */
@Composable
internal fun DisplayDirectSection(model: AppModel, virtual: Boolean, only: UUID? = null) {
    val context = LocalContext.current
    val display = model.display
    val pending = model.displayDirect
    val message = model.displayDirectMessage
    val peers = display.peers.filter { it.virtual == virtual && (only == null || it.id == only) }
    val peerIDs = peers.map { it.id }.toSet()
    val nearby = displayDirectCandidates(model.devices, only).filter { it.id !in peerIDs }
    DisposableEffect(virtual, only) {
        onDispose { model.cancelDisplayDirect(virtual, only) }
    }
    LaunchedEffect(pending, peers, display.showing, virtual) {
        if (pending != null && display.showing == null && (only == null || pending == only)) {
            val peer = peers.firstOrNull { it.id == pending }
            if (peer != null) {
                val (width, height) = screenPixels(context)
                display.use(peer, width, height)
                model.displayDirectUsed()
            }
        }
    }
    if (display.showing != null) return
    if (pending == null && message == null && nearby.isEmpty()) return
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (pending != null) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text(
                    L.t(
                        if (virtual) "Waiting for the computer to offer itself as a display…"
                        else "Waiting for the computer to share its screen…",
                    ),
                    modifier = Modifier.weight(1f),
                    style = MaterialTheme.typography.bodyMedium,
                )
                TextButton(onClick = { model.cancelDisplayDirect(virtual, only) }) {
                    Text(L.t("Cancel"))
                }
            }
        } else {
            if (nearby.isNotEmpty()) {
                Text(L.t("Nexus Direct"), style = MaterialTheme.typography.titleSmall)
                nearby.forEach { computer ->
                    OutlinedButton(
                        onClick = { model.requestDisplayDirect(computer.id, virtual, only) },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(L.f("Connect to %@", computer.name))
                    }
                }
            }
            if (message != null) {
                Text(
                    L.t(message),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }
    }
}
