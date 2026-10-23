package nexus.android.find

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.UUID

data class FindPeer(val id: UUID, val name: String)

@Composable
fun FindScreen(
    peers: List<FindPeer>,
    playingHere: Boolean,
    onPlay: (UUID) -> Unit,
    onStopRemote: (UUID) -> Unit,
    onStopHere: () -> Unit,
) {
    Column(
        Modifier.fillMaxSize().padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text(
            "Play a sound on a trusted device that is nearby. This phone does not search for itself.",
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (playingHere) {
            Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("This phone is playing a sound.", modifier = Modifier.weight(1f))
                    TextButton(onClick = onStopHere) { Text("Stop") }
                }
            }
        }
        if (peers.isEmpty()) {
            Text("No trusted device is nearby.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            peers.forEach { peer ->
                Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
                    Row(
                        Modifier.padding(start = 16.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(peer.name, modifier = Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                        TextButton(onClick = { onPlay(peer.id) }) { Text("Play sound") }
                        TextButton(onClick = { onStopRemote(peer.id) }) { Text("Stop") }
                    }
                }
            }
        }
    }
}
