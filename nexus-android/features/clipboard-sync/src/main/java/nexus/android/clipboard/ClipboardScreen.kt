package nexus.android.clipboard

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.UUID

class ClipboardItem(val id: UUID, val text: String?, val image: ByteArray?)

@Composable
fun ClipboardScreen(
    enabled: Boolean,
    onEnabled: (Boolean) -> Unit,
    peerNames: List<String>,
    status: String?,
    history: List<ClipboardItem>,
    footer: String,
    onPaste: () -> Unit,
    onCopy: (UUID) -> Unit,
) {
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            Text("Sync clipboard", style = MaterialTheme.typography.titleMedium)
            Switch(checked = enabled, onCheckedChange = onEnabled)
        }
        Button(onClick = onPaste, enabled = enabled && peerNames.isNotEmpty()) { Text("Paste") }
        Text(footer, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (status != null) Text(status)
        Text("Recent", style = MaterialTheme.typography.titleMedium)
        if (history.isEmpty()) {
            Text("Nothing copied yet.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            history.forEachIndexed { index, item ->
                if (index > 0) HorizontalDivider()
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(item.text ?: "Photo", modifier = Modifier.weight(1f))
                    TextButton(onClick = { onCopy(item.id) }) { Text("Copy") }
                }
            }
        }
    }
}
