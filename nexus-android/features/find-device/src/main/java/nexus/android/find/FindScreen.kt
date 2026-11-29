package nexus.android.find

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.ui.unit.dp
import java.util.UUID
import nexus.android.core.L
import nexus.android.ui.Card
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Empty
import nexus.android.ui.Page
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.ui.Modifier
import kotlinx.coroutines.delay

data class FindPeer(val id: UUID, val name: String)

/** The bar while this phone rings. It goes at the top of the Devices tab. */
fun LazyListScope.findPlayingItem(playingHere: Boolean, onStopHere: () -> Unit) {
    if (!playingHere) return
    item {
        Card(selected = true) {
            ItemRow(
                title = L.t("This phone is playing a sound."),
                icon = Icons.Filled.NotificationsActive,
                active = true,
                trailing = { FilledTonalButton(onClick = onStopHere) { Text(L.t("Stop")) } },
            )
        }
    }
}

/** Devices › Find device: a sound on a trusted device nearby. */
@Composable
fun FindPage(peers: List<FindPeer>, onPlay: (UUID) -> Unit, onStopRemote: (UUID) -> Unit) {
    Page {
        if (peers.isEmpty()) {
            item { Empty(Icons.AutoMirrored.Filled.VolumeUp, L.t("No trusted device is nearby."), L.t("Play a sound on a trusted device that is nearby. This phone does not search for itself.")) }
            return@Page
        }
        item {
            Group(peers.size) { index ->
                val peer = peers[index]
                ItemRow(
                    title = peer.name,
                    icon = Icons.AutoMirrored.Filled.VolumeUp,
                    trailing = {
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            FilledTonalIconButton(onClick = { onPlay(peer.id) }) {
                                Icon(Icons.AutoMirrored.Filled.VolumeUp, contentDescription = L.t("Play sound"))
                            }
                            IconButton(onClick = { onStopRemote(peer.id) }) { Icon(Icons.Filled.Stop, contentDescription = L.t("Stop")) }
                        }
                    },
                )
            }
        }
        item { Note(L.t("Play a sound on a trusted device that is nearby. This phone does not search for itself.")) }
    }
}

/**
 * Find on a device's own page: one wide button that rings the device, then stops it. The other device stops by
 * itself after a while, so the button goes back to Play sound after 20 seconds too.
 */
@Composable
fun FindSoundButton(online: Boolean, onPlay: () -> Unit, onStop: () -> Unit) {
    var ringing by remember { mutableStateOf(false) }
    LaunchedEffect(ringing) {
        if (ringing) {
            delay(20_000)
            ringing = false
        }
    }
    Button(
        onClick = {
            if (ringing) onStop() else onPlay()
            ringing = !ringing
        },
        enabled = online || ringing,
        modifier = Modifier.fillMaxWidth().height(52.dp),
        colors = if (ringing) ButtonDefaults.buttonColors(
            containerColor = MaterialTheme.colorScheme.error,
            contentColor = MaterialTheme.colorScheme.onError,
        ) else ButtonDefaults.buttonColors(),
    ) {
        Icon(if (ringing) Icons.Filled.Stop else Icons.AutoMirrored.Filled.VolumeUp, contentDescription = null)
        Spacer(Modifier.width(8.dp))
        Text(if (ringing) L.t("Stop sound") else L.t("Play sound"))
    }
}
