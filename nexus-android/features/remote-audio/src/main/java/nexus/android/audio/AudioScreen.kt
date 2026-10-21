package nexus.android.audio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

@Composable
fun AudioScreen(detail: String, microphoneOn: Boolean, connected: Boolean, onStop: () -> Unit) {
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Text(detail)
        Text("Microphone: ${if (microphoneOn) "On" else "Off"}")
        Text("Connection: ${if (connected) "Connected" else "Not connected"}")
        Button(onClick = onStop, enabled = connected) { Text("Stop") }
    }
}
