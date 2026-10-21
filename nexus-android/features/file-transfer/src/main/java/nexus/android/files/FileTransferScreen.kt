package nexus.android.files

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.Locale
import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TrustedDevice

data class TransferRow(
    val id: UUID,
    val peer: String,
    val file: String,
    val done: Long,
    val total: Long,
    val speed: Long,
    val state: String,
)

@Composable
fun FileTransferScreen(
    section: String,
    onSection: (String) -> Unit,
    devices: List<NexusDevice>,
    trusted: List<TrustedDevice>,
    logs: List<String>,
    selectedId: UUID?,
    onSelect: (UUID) -> Unit,
    transfers: List<TransferRow>,
    status: String?,
    startupError: String?,
    onSend: () -> Unit,
    onRemoveTrust: (UUID) -> Unit,
    onBlock: (UUID) -> Unit,
    onCancel: (UUID) -> Unit,
    onDismiss: (UUID) -> Unit,
) {
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("Nearby", "Trusted", "Log").forEach { name ->
                TextButton(onClick = { onSection(name) }) { Text(name) }
            }
        }
        if (startupError != null) Text(startupError)
        if (status != null) Text(status)
        when (section) {
            "Trusted" -> TrustedList(trusted, onRemoveTrust, onBlock)
            "Log" -> if (logs.isEmpty()) Text("Connection messages will show up here.") else logs.forEach { Text(it) }
            else -> NearbyList(devices, selectedId, onSelect, onSend)
        }
        transfers.forEach { row ->
            Column {
                Text(row.file)
                Text("${formatBytes(row.done)} / ${formatBytes(row.total)} · ${row.state}")
                Row {
                    TextButton(onClick = { onCancel(row.id) }) { Text("Cancel") }
                    TextButton(onClick = { onDismiss(row.id) }) { Text("Dismiss") }
                }
            }
        }
    }
}

@Composable
private fun NearbyList(devices: List<NexusDevice>, selectedId: UUID?, onSelect: (UUID) -> Unit, onSend: () -> Unit) {
    val nearby = devices.filter { it.trust != TRUST_BLOCKED }
    if (nearby.isEmpty()) {
        Text("Computers running Nexus on this network show up here.")
        return
    }
    nearby.forEach { device ->
        TextButton(onClick = { onSelect(device.id) }, modifier = Modifier.fillMaxWidth()) {
            val mark = if (device.id == selectedId) "Selected · " else ""
            val trust = when (device.trust) {
                TRUST_TRUSTED -> "Trusted"
                else -> "Nearby"
            }
            Text("$mark${device.name} · $trust · ${device.platform}")
        }
    }
    Button(onClick = onSend, enabled = devices.any { it.id == selectedId && it.canSendFiles }) {
        Text("Send files")
    }
}

@Composable
private fun TrustedList(trusted: List<TrustedDevice>, onRemove: (UUID) -> Unit, onBlock: (UUID) -> Unit) {
    val rows = trusted.filter { it.trust == TRUST_TRUSTED }
    if (rows.isEmpty()) {
        Text("Accept a pairing request to send files.")
        return
    }
    rows.forEach { device ->
        Text(device.name)
        Row {
            TextButton(onClick = { onRemove(device.id) }) { Text("Remove") }
            TextButton(onClick = { onBlock(device.id) }) { Text("Block") }
        }
    }
}

fun formatBytes(value: Long): String {
    if (value < 1024) return "$value B"
    val units = arrayOf("KB", "MB", "GB", "TB")
    var amount = value.toDouble()
    var index = -1
    while (amount >= 1024 && index < units.lastIndex) {
        amount /= 1024
        index++
    }
    return String.format(Locale.US, "%.1f %s", amount, units[index])
}
