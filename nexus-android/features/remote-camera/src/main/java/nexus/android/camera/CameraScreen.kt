package nexus.android.camera

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.LinkOff
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material.icons.filled.VideocamOff
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import nexus.android.core.L

/** The Camera as a card: state, what the computer asked for, the connection, and Stop. */
@Composable
fun CameraScreen(detail: String, cameraOn: Boolean, connected: Boolean, onStop: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Surface(shape = MaterialTheme.shapes.large, color = scheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier
                        .size(52.dp)
                        .clip(CircleShape)
                        .background(if (cameraOn) scheme.primary else scheme.surfaceContainerHigh),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        if (cameraOn) Icons.Filled.Videocam else Icons.Filled.VideocamOff,
                        contentDescription = null,
                        tint = if (cameraOn) scheme.onPrimary else scheme.onSurfaceVariant,
                    )
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(L.t("Camera"), style = MaterialTheme.typography.titleMedium)
                    Text(L.t(detail), color = scheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                }
                Text(
                    if (cameraOn) L.t("On") else L.t("Off"),
                    fontWeight = FontWeight.SemiBold,
                    style = MaterialTheme.typography.labelLarge,
                    color = if (cameraOn) scheme.primary else scheme.onSurfaceVariant,
                )
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                AssistChip(
                    onClick = {},
                    enabled = false,
                    label = { Text(if (connected) L.t("Connected") else L.t("Not connected")) },
                    leadingIcon = {
                        Icon(if (connected) Icons.Filled.Link else Icons.Filled.LinkOff, contentDescription = null, modifier = Modifier.size(AssistChipDefaults.IconSize))
                    },
                    colors = AssistChipDefaults.assistChipColors(
                        disabledLabelColor = if (connected) scheme.onSurface else scheme.onSurfaceVariant,
                        disabledLeadingIconContentColor = if (connected) scheme.primary else scheme.onSurfaceVariant,
                    ),
                )
                Box(Modifier.weight(1f))
                OutlinedButton(onClick = onStop, enabled = connected) { Text(L.t("Stop")) }
            }
        }
    }
}
