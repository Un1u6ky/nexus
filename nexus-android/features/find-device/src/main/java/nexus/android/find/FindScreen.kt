package nexus.android.find

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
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
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text("Play a sound on a trusted device that is nearby. This phone does not search for itself.")
        if (playingHere) {
            Row {
                Text("This phone is playing a sound.")
                TextButton(onClick = onStopHere) { Text("Stop") }
            }
        }
        if (peers.isEmpty()) {
            Text("No trusted device is nearby.")
        } else {
            peers.forEach { peer ->
                Text(peer.name)
                Row {
                    TextButton(onClick = { onPlay(peer.id) }) { Text("Play sound") }
                    TextButton(onClick = { onStopRemote(peer.id) }) { Text("Stop") }
                }
            }
        }
    }
}
