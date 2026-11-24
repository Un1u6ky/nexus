package nexus.android.audio

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Mic
import androidx.compose.runtime.Composable
import nexus.android.ui.CaptureCard
import nexus.android.ui.LevelBar

/** The Microphone as a card, like the Camera. While a computer listens, a bar follows how loud the phone hears. */
@Composable
fun AudioScreen(detail: String, microphoneOn: Boolean, connected: Boolean, level: Float, onStop: () -> Unit) {
    CaptureCard(Icons.Filled.Mic, "Microphone", on = microphoneOn, connected = connected, onStop = onStop, note = detail) {
        if (connected && microphoneOn) LevelBar(level)
    }
}
