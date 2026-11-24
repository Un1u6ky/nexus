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
