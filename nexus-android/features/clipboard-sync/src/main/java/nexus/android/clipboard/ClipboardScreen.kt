package nexus.android.clipboard

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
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
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Sync clipboard")
        Switch(checked = enabled, onCheckedChange = onEnabled)
        Button(onClick = onPaste, enabled = enabled && peerNames.isNotEmpty()) { Text("Paste") }
        Text(footer)
        if (status != null) Text(status)
        Text("Recent")
        if (history.isEmpty()) {
            Text("Nothing copied yet.")
        } else {
            history.forEach { item ->
                Text(item.text ?: "Photo")
                TextButton(onClick = { onCopy(item.id) }) { Text("Copy") }
            }
        }
    }
}
