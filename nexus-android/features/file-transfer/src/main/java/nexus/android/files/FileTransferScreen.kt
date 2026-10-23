package nexus.android.files

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.PhoneIphone
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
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
    onSendPhotos: () -> Unit,
    onRemoveTrust: (UUID) -> Unit,
    onBlock: (UUID) -> Unit,
    onCancel: (UUID) -> Unit,
    onDismiss: (UUID) -> Unit,
) {
    val sections = listOf("Nearby", "Trusted", "Log")
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            sections.forEachIndexed { index, name ->
                SegmentedButton(
                    selected = section == name,
                    onClick = { onSection(name) },
                    shape = androidx.compose.material3.SegmentedButtonDefaults.itemShape(index, sections.size),
                ) { Text(name) }
            }
        }
        if (startupError != null) Text(startupError, color = MaterialTheme.colorScheme.error)
        if (status != null) Text(status, color = MaterialTheme.colorScheme.onSurfaceVariant)
        transfers.forEach { row ->
            Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                        TransferMark(row)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(row.file, fontWeight = FontWeight.Medium)
                            Text("${formatBytes(row.done)} / ${formatBytes(row.total)} · ${row.state}", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            TransferBar(row)
                        }
                    }
                    Row {
                        TextButton(onClick = { onCancel(row.id) }) { Text("Cancel") }
                        TextButton(onClick = { onDismiss(row.id) }) { Text("Dismiss") }
                    }
                }
            }
        }
        when (section) {
            "Trusted" -> TrustedList(trusted, onRemoveTrust, onBlock)
            "Log" -> if (logs.isEmpty()) {
                Text("Connection messages will show up here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else {
                logs.forEach { Text(it) }
            }
            else -> NearbyList(devices, selectedId, onSelect, onSend, onSendPhotos)
        }
    }
}

fun transferFraction(done: Long, total: Long, state: String): Float {
    if (state == "Completed") return 1f
    if (total <= 0L) return 0f
    return (done.toFloat() / total.toFloat()).coerceIn(0f, 1f)
}

@Composable
private fun TransferMark(row: TransferRow) {
    val fraction = transferFraction(row.done, row.total, row.state)
    val color = MaterialTheme.colorScheme.primary
    val track = MaterialTheme.colorScheme.outline
    Box(Modifier.size(52.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(52.dp)) {
            val stroke = Stroke(width = 5.dp.toPx(), cap = StrokeCap.Round)
            drawArc(track, 0f, 360f, false, style = stroke)
            val sweep = if (row.state == "Transferring" && row.total <= 0L) 90f else 360f * fraction
            if (sweep > 0f) {
                drawArc(color, -90f, sweep, false, style = stroke)
            }
        }
        Icon(
            when (row.state) {
                "Completed" -> Icons.Filled.Check
                "Failed", "Cancelled" -> Icons.Filled.Close
                else -> Icons.Filled.Download
            },
            contentDescription = null,
            modifier = Modifier.size(22.dp),
            tint = color,
        )
    }
}

@Composable
private fun TransferBar(row: TransferRow) {
    val fraction = transferFraction(row.done, row.total, row.state).coerceIn(0f, 1f)
    val color = MaterialTheme.colorScheme.primary
    val track = MaterialTheme.colorScheme.outline.copy(alpha = 0.45f)
    Canvas(
        Modifier
            .fillMaxWidth()
            .height(12.dp)
            .clip(RoundedCornerShape(6.dp)),
    ) {
        drawRect(track)
        drawRect(color, size = Size(size.width * fraction, size.height))
    }
}

@Composable
private fun NearbyList(
    devices: List<NexusDevice>,
    selectedId: UUID?,
    onSelect: (UUID) -> Unit,
    onSend: () -> Unit,
    onSendPhotos: () -> Unit,
) {
    val nearby = devices.filter { it.trust != TRUST_BLOCKED }
    if (nearby.isEmpty()) {
        Text("Computers running Nexus on this network show up here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }
    nearby.forEach { device ->
        val selected = device.id == selectedId
        Surface(
            shape = MaterialTheme.shapes.large,
            color = if (selected) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainer,
            modifier = Modifier
                .fillMaxWidth()
                .clickable { onSelect(device.id) },
        ) {
            Row(Modifier.padding(14.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    platformIcon(device.platform),
                    contentDescription = null,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.16f))
                        .padding(10.dp),
                    tint = MaterialTheme.colorScheme.primary,
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(device.name, style = MaterialTheme.typography.titleMedium)
                    if (device.host.isNotEmpty()) {
                        Text(device.host, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(deviceLine(device), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
    }
    val canSend = devices.any { it.id == selectedId && it.canSendFiles }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(onClick = onSend, enabled = canSend) { Text("Send files") }
        OutlinedButton(onClick = onSendPhotos, enabled = canSend) { Text("Send photos") }
    }
}

@Composable
private fun TrustedList(trusted: List<TrustedDevice>, onRemove: (UUID) -> Unit, onBlock: (UUID) -> Unit) {
    val rows = trusted.filter { it.trust == TRUST_TRUSTED }
    if (rows.isEmpty()) {
        Text("Accept a pairing request to send files.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }
    rows.forEach { device ->
        Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(device.name, fontWeight = FontWeight.Medium)
                Text(platformLabel(device.platform), color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row {
                    TextButton(onClick = { onRemove(device.id) }) { Text("Remove") }
                    TextButton(onClick = { onBlock(device.id) }) { Text("Block") }
                }
            }
        }
    }
}

private fun deviceLine(device: NexusDevice): String {
    val link = when {
        device.lan -> "LAN"
        device.bluetooth -> "Bluetooth"
        else -> null
    }
    val presence = if (device.online) "Online" else "Offline"
    return listOfNotNull(platformLabel(device.platform), link, presence).joinToString(" · ")
}

fun platformLabel(platform: String): String = when (platform.lowercase()) {
    "ios" -> "iOS"
    "macos" -> "macOS"
    "windows" -> "Windows"
    "android" -> "Android"
    "linux" -> "Linux"
    else -> if (platform.isBlank()) "Nexus" else platform.replaceFirstChar { it.titlecase() }
}

fun platformIcon(platform: String): ImageVector = when (platform.lowercase()) {
    "ios" -> Icons.Filled.PhoneIphone
    "macos" -> Icons.Filled.Laptop
    "windows" -> Icons.Filled.DesktopWindows
    "android" -> Icons.Filled.Smartphone
    else -> Icons.Filled.Devices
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
