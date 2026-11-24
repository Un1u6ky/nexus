package nexus.android.camera

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.runtime.Composable
import nexus.android.ui.CaptureCard

/** The Camera as a card: Connected or Not connected under its name, and Stop, which lights up while a computer uses it. */
@Composable
fun CameraScreen(detail: String, cameraOn: Boolean, connected: Boolean, onStop: () -> Unit) {
    CaptureCard(Icons.Filled.Videocam, "Camera", on = cameraOn, connected = connected, onStop = onStop, note = detail)
}
