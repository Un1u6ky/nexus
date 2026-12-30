package nexus.android.files

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.material3.VerticalDivider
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
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.PhoneIphone
import androidx.compose.material.icons.filled.TabletMac
import androidx.compose.material.icons.filled.TabletAndroid
import androidx.compose.material.icons.filled.HourglassEmpty
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material.icons.filled.WifiOff
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import java.util.Locale
import java.util.UUID
import nexus.android.core.NexusDevice
import nexus.android.core.TRUST_BLOCKED
import nexus.android.core.TRUST_TRUSTED
import nexus.android.core.TrustedDevice
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.RadioButton
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import nexus.android.core.L
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.layout.width
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.DpOffset
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Apps
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Movie
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.Block
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Upload
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.runtime.LaunchedEffect
import java.text.DateFormat
import java.util.Date
import nexus.android.ui.NavRow
import nexus.android.ui.OnlineGreen
import nexus.android.ui.PendingOrange
import nexus.android.ui.ScanningRow
import nexus.android.ui.Banner
import nexus.android.ui.Card
import nexus.android.ui.Empty
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle

data class TransferRow(
    val id: UUID,
    val peer: String,
    val file: String,
    val done: Long,
    val total: Long,
    val speed: Long,
    val state: String,
    /** The button that leads to the saved copy: Open for a file, Show folder for a folder. Null while there is none. */
    val opens: String? = null,
)

/**
 * The devices Files can send to: confirmed ones first, then unconfirmed ones that are on this network.
 * Files are the one thing an unconfirmed device can take; its person is asked first.
 */
fun sendTargets(devices: List<NexusDevice>): List<NexusDevice> {
    val trusted = devices.filter { it.trust == TRUST_TRUSTED }
    val strangers = devices.filter { it.trust != TRUST_TRUSTED && it.trust != TRUST_BLOCKED && it.canSendFiles }
    return trusted.sortedByDescending { it.online } + strangers
}

@Composable
fun FileTransferScreen(
    devices: List<NexusDevice>,
    selectedId: UUID?,
    onSelect: (UUID) -> Unit,
    transfers: List<TransferRow>,
    recent: List<TransferRecord>,
    status: String?,
    startupError: String?,
    bluetoothNote: String?,
    onSend: () -> Unit,
    onSendPhotos: () -> Unit,
    onCancel: (UUID) -> Unit,
    onDismiss: (UUID) -> Unit,
    onOpen: (UUID) -> Unit = {},
    onAllRecent: () -> Unit = {},
    tablet: Boolean = false,
    dropPanel: (@Composable () -> Unit)? = null,
) {
    val targets = sendTargets(devices)
    val chosen = targets.firstOrNull { it.id == selectedId } ?: targets.firstOrNull()
    // The first device is picked once, when nothing was picked yet, so the buttons have a target.
    if (chosen != null && chosen.id != selectedId) LaunchedEffect(chosen.id) { onSelect(chosen.id) }
    // An unconfirmed device takes files only after this phone's person says so here, and its person accepts them there.
    var asking by remember { mutableStateOf<(() -> Unit)?>(null) }
    val guarded = { pick: () -> Unit -> if (chosen != null && chosen.trust != TRUST_TRUSTED) asking = pick else pick() }
    asking?.let { pick ->
        AlertDialog(
            onDismissRequest = { asking = null },
            title = { Text(L.t("Send to an unconfirmed device?")) },
            text = { Text(L.f("%@ is not confirmed. Its person is asked to accept the files. Send only to a device you recognize.", chosen?.name.orEmpty())) },
            confirmButton = { TextButton(onClick = { asking = null; pick() }) { Text(L.t("Send")) } },
            dismissButton = { TextButton(onClick = { asking = null }) { Text(L.t("Cancel")) } },
        )
    }
    val sendPanel: LazyListScope.() -> Unit = {
        if (startupError != null) item { Banner(startupError, error = true) }
        if (bluetoothNote != null) item { Banner(bluetoothNote, error = true) }
        item { Banner(status) }
        item { SectionTitle(L.t("Send to")) }
        if (chosen == null) {
            item { Empty(Icons.Filled.Devices, L.t("No device yet"), L.t("Devices with Nexus on this network show up here.")) }
        } else {
            item { DevicePicker(targets, chosen, onSelect) }
            if (chosen.canSendFiles) {
                item {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { guarded(onSend) }, modifier = Modifier.weight(1f)) {
                            Icon(Icons.Filled.AttachFile, contentDescription = null)
                            Text(L.t("Files"), modifier = Modifier.padding(start = 8.dp))
                        }
                        FilledTonalButton(onClick = { guarded(onSendPhotos) }, modifier = Modifier.weight(1f)) {
                            Icon(Icons.Filled.Photo, contentDescription = null)
                            Text(L.t("Photos"), modifier = Modifier.padding(start = 8.dp))
                        }
                    }
                }
            } else {
                item {
                    val away = !chosen.online
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            if (away) Icons.Filled.WifiOff else Icons.Filled.HourglassEmpty,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            if (away) L.t("Offline. Files can be sent when it is back on the network.")
                            else L.t("This computer is not ready for a file yet."),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                }
            }
        }
        if (chosen?.trust == TRUST_TRUSTED && chosen.canSendFiles && dropPanel != null) item { dropPanel() }
    }
    val historyPanel: LazyListScope.() -> Unit = {
        if (transfers.isNotEmpty()) {
            item { SectionTitle(L.t("Transfers")) }
            items(transfers, key = { it.id }) { row ->
                Card(modifier = Modifier.animateItem()) {
                    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                        TransferMark(row)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(row.file, fontWeight = FontWeight.Medium, maxLines = 2)
                            Text(
                                "${formatBytes(row.done)} / ${formatBytes(row.total)} · ${L.t(row.state)}",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodyMedium,
                            )
                            TransferBar(row)
                        }
                    }
                    Row {
                        row.opens?.let { label -> TextButton(onClick = { onOpen(row.id) }) { Text(L.t(label)) } }
                        if (row.state == "Transferring") TextButton(onClick = { onCancel(row.id) }) { Text(L.t("Cancel")) }
                        TextButton(onClick = { onDismiss(row.id) }) { Text(L.t("Dismiss")) }
                    }
                }
            }
        }
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                SectionTitle(L.t("Recent transfers"), Modifier.weight(1f))
                if (recent.size > TransferHistory.SHOWN) {
                    TextButton(onClick = onAllRecent, modifier = Modifier.padding(top = 12.dp)) {
                        Text(L.t("All"))
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        if (recent.isEmpty()) {
            item { Note(L.t("Files sent and received show up here.")) }
        } else {
            item { RecentTransfers(recent.take(TransferHistory.SHOWN)) }
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        if (tablet && maxWidth >= 680.dp) {
            val sendWidth = minOf(360.dp, maxWidth * 0.42f)
            Row(Modifier.fillMaxSize()) {
                Page(Modifier.width(sendWidth).fillMaxHeight(), content = sendPanel)
                VerticalDivider()
                Page(Modifier.weight(1f).fillMaxHeight(), content = historyPanel)
            }
        } else {
            Page {
                sendPanel()
                historyPanel()
            }
        }
    }
}

/**
 * The chosen device as a card. A tap drops a rounded panel down under it, as wide as the card: each device with
 * its icon on a tile, its name, the dot with Online or Offline and Trusted or Not confirmed, and a check on the
 * chosen one. Confirmed and unconfirmed devices sit under their own small headings.
 */
@Composable
private fun DevicePicker(targets: List<NexusDevice>, chosen: NexusDevice, onSelect: (UUID) -> Unit) {
    var open by remember { mutableStateOf(false) }
    var width by remember { mutableStateOf(0) }
    val density = LocalDensity.current
    val scheme = MaterialTheme.colorScheme
    val turn by animateFloatAsState(if (open) 180f else 0f, label = "chevron")
    Box {
        Surface(
            onClick = { open = true },
            shape = MaterialTheme.shapes.extraLarge,
            color = scheme.surfaceContainer,
            modifier = Modifier.fillMaxWidth().onSizeChanged { width = it.width },
        ) {
            Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                DeviceTile(chosen, selected = false, size = 56)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(chosen.name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    PresenceLine(chosen)
                }
                Icon(
                    Icons.Filled.KeyboardArrowDown,
                    contentDescription = L.t("Choose a device"),
                    tint = scheme.onSurfaceVariant,
                    modifier = Modifier.rotate(turn),
                )
            }
        }
        DropdownMenu(
            expanded = open,
            onDismissRequest = { open = false },
            offset = DpOffset(0.dp, 8.dp),
            shape = RoundedCornerShape(28.dp),
            containerColor = scheme.surfaceContainerHigh,
            shadowElevation = 12.dp,
            modifier = Modifier.width(with(density) { width.toDp() }),
        ) {
            val confirmed = targets.filter { it.trust == TRUST_TRUSTED }
            val others = targets.filter { it.trust != TRUST_TRUSTED }
            listOf("Confirmed" to confirmed, "Unconfirmed" to others).forEach { (heading, devices) ->
                if (devices.isEmpty()) return@forEach
                if (others.isNotEmpty()) {
                    Text(
                        L.t(heading),
                        style = MaterialTheme.typography.labelLarge,
                        color = scheme.primary,
                        modifier = Modifier.padding(start = 20.dp, top = 10.dp, bottom = 4.dp),
                    )
                }
                devices.forEach { device ->
                    val picked = device.id == chosen.id
                    Surface(
                        onClick = {
                            open = false
                            onSelect(device.id)
                        },
                        shape = RoundedCornerShape(20.dp),
                        color = if (picked) scheme.secondaryContainer else Color.Transparent,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 2.dp),
                    ) {
                        Row(
                            Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                            horizontalArrangement = Arrangement.spacedBy(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            DeviceTile(device, selected = picked, size = 44)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(device.name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                PresenceLine(device)
                            }
                            if (picked) {
                                Box(
                                    Modifier.size(24.dp).clip(CircleShape).background(scheme.primary),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.Filled.Check, contentDescription = null, tint = scheme.onPrimary, modifier = Modifier.size(16.dp))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/** A device's platform icon on a rounded tile; the chosen one in the menu is filled with the primary colour. */
@Composable
private fun DeviceTile(device: NexusDevice, selected: Boolean, size: Int) {
    val scheme = MaterialTheme.colorScheme
    Box(
        Modifier
            .size(size.dp)
            .clip(RoundedCornerShape((size * 0.29f).dp))
            .background(if (selected) scheme.primary else scheme.secondaryContainer),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            platformIcon(presentationPlatform(device.platform, device.capabilities)),
            contentDescription = null,
            tint = if (selected) scheme.onPrimary else scheme.onSecondaryContainer,
            modifier = Modifier.size((size * 0.54f).dp),
        )
    }
}

/** Under the name: the dot, Online or Offline, and whether the device is trusted. */
@Composable
private fun PresenceLine(device: NexusDevice) {
    val scheme = MaterialTheme.colorScheme
    val trusted = device.trust == TRUST_TRUSTED
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier
                .size(10.dp)
                .clip(CircleShape)
                .background(if (!device.online) scheme.onSurfaceVariant else if (trusted) OnlineGreen else PendingOrange),
        )
        Text(
            listOf(if (device.online) "Online" else "Offline", if (trusted) "Trusted" else "Not confirmed").joinToString(" · ") { L.t(it) },
            color = scheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium,
        )
    }
}

/** Recent transfers as rows: a tile for the kind of file, its name, Sent to or Received from, the time, and a check. */
@Composable
fun RecentTransfers(records: List<TransferRecord>) {
    Group(records.size) { index ->
        val record = records[index]
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            KindTile(FileKinds.of(record.file))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(record.file, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    if (record.incoming) L.f("Received from %@", record.peer) else L.f("Sent to %@", record.peer),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            // The time and a small check share the right edge, so the name and the device keep the room.
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(whenText(record.time), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Icon(Icons.Filled.CheckCircle, contentDescription = L.t("Completed"), tint = OnlineGreen, modifier = Modifier.size(16.dp))
            }
        }
    }
}

/** Today a transfer shows its time; an earlier one its date. */
private fun whenText(time: Long): String {
    val day = java.util.Calendar.getInstance()
    val then = java.util.Calendar.getInstance().apply { timeInMillis = time }
    val today = day.get(java.util.Calendar.YEAR) == then.get(java.util.Calendar.YEAR) &&
        day.get(java.util.Calendar.DAY_OF_YEAR) == then.get(java.util.Calendar.DAY_OF_YEAR)
    val format = if (today) DateFormat.getTimeInstance(DateFormat.SHORT) else DateFormat.getDateInstance(DateFormat.SHORT)
    return format.format(Date(time))
}

/** A rounded coloured tile: PDF, ZIP, or DOC in letters, or a symbol for pictures, video, sound, and other files. */
@Composable
private fun KindTile(kind: FileKind) {
    val (color, letters, icon) = when (kind) {
        FileKind.PDF -> Triple(Color(0xFFE5484D), "PDF", null)
        FileKind.ARCHIVE -> Triple(Color(0xFFF5A524), "ZIP", null)
        FileKind.DOCUMENT -> Triple(Color(0xFF2F6FEB), "DOC", null)
        FileKind.IMAGE -> Triple(Color(0xFF3AA0F3), null, Icons.Filled.Image)
        FileKind.VIDEO -> Triple(Color(0xFF8B5CF6), null, Icons.Filled.Movie)
        FileKind.AUDIO -> Triple(Color(0xFFEC4899), null, Icons.Filled.MusicNote)
        FileKind.APP -> Triple(Color(0xFF5E5CE6), null, Icons.Filled.Apps)
        FileKind.CODE -> Triple(Color(0xFF30B0C7), null, Icons.Filled.Code)
        FileKind.OTHER -> Triple(Color(0xFF8E8E93), null, Icons.AutoMirrored.Filled.InsertDriveFile)
    }
    Box(
        Modifier.size(44.dp).clip(RoundedCornerShape(12.dp)).background(color),
        contentAlignment = Alignment.Center,
    ) {
        if (letters != null) {
            Text(letters, color = Color.White, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Bold)
        } else if (icon != null) {
            Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(24.dp))
        }
    }
}

fun transferFraction(done: Long, total: Long, state: String): Float {
    if (state == "Completed") return 1f
    if (total <= 0L || done <= 0L) return 0f
    return (done.toDouble() / total.toDouble()).toFloat().coerceIn(0f, 1f)
}

@Composable
private fun TransferMark(row: TransferRow) {
    val fraction = transferFraction(row.done, row.total, row.state)
    val color = when (row.state) {
        "Completed" -> OnlineGreen
        "Failed" -> MaterialTheme.colorScheme.error
        "Cancelled" -> MaterialTheme.colorScheme.outline
        else -> MaterialTheme.colorScheme.primary
    }
    val track = MaterialTheme.colorScheme.secondaryContainer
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
    LinearProgressIndicator(
        progress = { fraction },
        modifier = Modifier
            .fillMaxWidth()
            .height(8.dp)
            .clip(RoundedCornerShape(4.dp)),
        // A stopped transfer must not look as if it still runs.
        color = when (row.state) {
            "Completed" -> OnlineGreen
            "Failed" -> MaterialTheme.colorScheme.error
            "Cancelled" -> MaterialTheme.colorScheme.outline
            else -> MaterialTheme.colorScheme.primary
        },
        trackColor = MaterialTheme.colorScheme.secondaryContainer,
        drawStopIndicator = {},
    )
}

/**
 * The Devices tab: confirmed devices with Remove and Block under each, then the pages Add device, Device info,
 * Find device, and Blocked. Add device counts the devices on this network that wait for confirmation.
 */
@Composable
fun DevicesScreen(
    devices: List<NexusDevice>,
    trusted: List<TrustedDevice>,
    status: String?,
    presence: (UUID) -> String? = { null },
    displayPlatform: (UUID) -> String? = { null },
    onAdd: () -> Unit = {},
    onOpen: (UUID) -> Unit = {},
    onBlocked: () -> Unit = {},
    /** The battery at the end of a confirmed device's row, drawn by the window from the device's details. */
    battery: @Composable (UUID) -> Unit = {},
    selectedDevice: UUID? = null,
    listState: LazyListState = rememberLazyListState(),
    top: LazyListScope.() -> Unit = {},
) {
    val waiting = devices.filter { it.trust != TRUST_TRUSTED && it.trust != TRUST_BLOCKED }
    val confirmed = trusted.filter { it.trust == TRUST_TRUSTED }
    val blocked = trusted.count { it.trust == TRUST_BLOCKED }
    val online = devices.associateBy { it.id }
    Page(state = listState) {
        item { Note(L.t("Connect and manage your devices.")) }
        item { Banner(status) }
        top()
        item { SectionTitle(L.t("Confirmed")) }
        if (confirmed.isEmpty()) {
            item { Note(L.t("Confirmed devices can be used from the other tabs.")) }
        } else {
            item {
                Group(confirmed.size) { index ->
                    val device = confirmed[index]
                    val live = online[device.id]
                    val platform = displayPlatform(device.id) ?: presentationPlatform(device.platform, live?.capabilities.orEmpty())
                    val line = listOfNotNull(
                        live?.let { deviceLine(it, platform) } ?: listOf(L.t(platformLabel(platform)), L.t("Offline")).joinToString(" · "),
                        presence(device.id),
                    ).joinToString(" · ")
                    // A device opens its own page with its details, Find device, Remove, and Block.
                    Surface(color = if (device.id == selectedDevice) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent) {
                        ItemRow(
                            title = device.name,
                            detail = line,
                            icon = platformIcon(platform),
                            active = live?.online == true,
                            online = live?.online == true,
                            onClick = { onOpen(device.id) },
                            trailing = {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    battery(device.id)
                                    if (selectedDevice == null) Icon(
                                        Icons.AutoMirrored.Filled.KeyboardArrowRight,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            },
                        )
                    }
                }
            }
            item { Note(L.t("Tap a device to see its details, actions, and permissions.")) }
        }
        item { Box(Modifier.height(4.dp)) }
        item {
            Group(2) { index ->
                when (index) {
                    0 -> NavRow(L.t("Add device"), Icons.Filled.Add, badge = waiting.size, onClick = onAdd)
                    else -> NavRow(L.t("Blocked"), Icons.Filled.Block, count = blocked, onClick = onBlocked)
                }
            }
        }
    }
}

/**
 * Devices › Add device: the search for new devices on this network, and each device that waits, with Confirm
 * and Block under it. A blocked device moves to Blocked and is not offered here again.
 */
@Composable
fun AddDeviceScreen(
    devices: List<NexusDevice>,
    trusting: UUID?,
    onTrust: (UUID) -> Unit,
    onBlock: (UUID) -> Unit,
) {
    val waiting = devices.filter { it.trust != TRUST_TRUSTED && it.trust != TRUST_BLOCKED }
    Page {
        item { ScanningRow(L.t("Looking for new devices on this network…")) }
        if (waiting.isEmpty()) {
            item { Note(L.t("Devices on this network that still need confirmation show up here.")) }
            return@Page
        }
        item { SectionTitle(L.t("Waiting")) }
        item {
            Group(waiting.size) { index ->
                val device = waiting[index]
                Column {
                    ItemRow(
                        title = device.name,
                        detail = deviceLine(device),
                        icon = platformIcon(presentationPlatform(device.platform, device.capabilities)),
                        online = device.online,
                        pending = true,
                    )
                    Row(
                        Modifier.padding(start = 76.dp, end = 16.dp, bottom = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        val small = Modifier.height(32.dp)
                        val inner = androidx.compose.foundation.layout.PaddingValues(horizontal = 14.dp)
                        if (device.canConfirm) {
                            Button(
                                onClick = { onTrust(device.id) },
                                enabled = trusting == null,
                                modifier = small,
                                contentPadding = inner,
                            ) {
                                Text(if (trusting == device.id) L.t("Waiting") else L.t("Confirm"), style = MaterialTheme.typography.labelLarge)
                            }
                        }
                        FilledTonalButton(
                            onClick = { onBlock(device.id) },
                            enabled = trusting != device.id,
                            modifier = small,
                            contentPadding = inner,
                            colors = ButtonDefaults.filledTonalButtonColors(
                                containerColor = MaterialTheme.colorScheme.errorContainer,
                                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                            ),
                        ) { Text(L.t("Block"), style = MaterialTheme.typography.labelLarge) }
                    }
                }
            }
        }
        item { Note(L.t("Confirm a device here before using it from the other tabs. Only files can go to a device that is not confirmed.")) }
    }
}

/** Devices › Blocked: blocked devices stay off every tab until they are unblocked here. */
@Composable
fun BlockedScreen(trusted: List<TrustedDevice>, onUnblock: (UUID) -> Unit, displayPlatform: (UUID) -> String? = { null }) {
    val blocked = trusted.filter { it.trust == TRUST_BLOCKED }
    Page {
        if (blocked.isEmpty()) {
            item { Empty(Icons.Filled.Block, L.t("No blocked devices"), L.t("Blocked devices stay off the other tabs.")) }
            return@Page
        }
        item {
            Group(blocked.size) { index ->
                val device = blocked[index]
                val platform = displayPlatform(device.id) ?: presentationPlatform(device.platform, emptyList())
                // Unblock sits small under the name, as Remove and Block do on Devices, so a long name keeps its line.
                Column {
                    ItemRow(
                        title = device.name.ifBlank { L.t("Blocked device") },
                        detail = L.t(platformLabel(platform)),
                        icon = platformIcon(platform),
                    )
                    FilledTonalButton(
                        onClick = { onUnblock(device.id) },
                        modifier = Modifier.padding(start = 76.dp, bottom = 10.dp).height(32.dp),
                        contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 14.dp),
                    ) { Text(L.t("Unblock"), style = MaterialTheme.typography.labelLarge) }
                }
            }
        }
        item { Note(L.t("Blocked devices stay off the other tabs.")) }
    }
}

/** The Devices tab says how a device is reached: over the local network, over Bluetooth, or both. */
fun deviceLine(device: NexusDevice, platform: String = presentationPlatform(device.platform, device.capabilities)): String = DeviceLines.devices(device, platform).joinToString(" · ") { L.t(it) }

/** Files says what the device is, whether it is there, and whether it is trusted. */
private fun sendLine(device: NexusDevice): String = DeviceLines.send(device).joinToString(" · ") { L.t(it) }

/** The parts of the line under a device name, in English. No address: it is of no use to the person. */
object DeviceLines {
    fun devices(device: NexusDevice, platform: String = presentationPlatform(device.platform, device.capabilities)): List<String> = listOfNotNull(
        platformLabel(platform),
        "Nexus Direct".takeIf { device.direct },
        "LAN".takeIf { device.lan && !device.direct },
        "BLE".takeIf { device.bluetooth },
        if (device.online) "Online" else "Offline",
    )

    fun send(device: NexusDevice): List<String> = listOf(
        platformLabel(presentationPlatform(device.platform, device.capabilities)),
        if (device.online) "Online" else "Offline",
        if (device.trust == TRUST_TRUSTED) "Trusted" else "Not confirmed",
    )
}

fun presentationPlatform(platform: String, capabilities: List<String>, system: String? = null): String {
    val phoneClient = "phone-client" in capabilities
    return when {
        platform.equals("android", true) && phoneClient -> "android-tablet"
        platform.equals("ios", true) && (phoneClient || system?.startsWith("iPadOS", ignoreCase = true) == true) -> "ipados"
        else -> platform
    }
}

fun platformLabel(platform: String): String = when (platform.lowercase()) {
    "ios" -> "iOS"
    "ipados" -> "iPadOS"
    "macos" -> "macOS"
    "windows" -> "Windows"
    "android", "android-tablet" -> "Android"
    "linux" -> "Linux"
    else -> if (platform.isBlank()) "Nexus" else platform.replaceFirstChar { it.titlecase() }
}

fun platformIcon(platform: String): ImageVector = when (platform.lowercase()) {
    "ios" -> Icons.Filled.PhoneIphone
    "ipados" -> Icons.Filled.TabletMac
    "macos" -> Icons.Filled.Laptop
    "windows" -> Icons.Filled.DesktopWindows
    "android" -> Icons.Filled.Smartphone
    "android-tablet" -> Icons.Filled.TabletAndroid
    "linux" -> LinuxComputer
    else -> Icons.Filled.Devices
}

private val LinuxComputer: ImageVector = ImageVector.Builder(
    name = "LinuxComputer",
    defaultWidth = 24.dp,
    defaultHeight = 24.dp,
    viewportWidth = 24f,
    viewportHeight = 24f,
).apply {
    path(fill = SolidColor(Color.Black), pathFillType = PathFillType.EvenOdd) {
        moveTo(19.62f, 1.93f)
        lineTo(20.46f, 1.93f)
        lineTo(21.23f, 2.21f)
        lineTo(21.89f, 2.85f)
        lineTo(22.28f, 3.77f)
        lineTo(22.28f, 16.79f)
        lineTo(22.02f, 17.49f)
        lineTo(21.54f, 18.11f)
        lineTo(21.12f, 18.41f)
        lineTo(20.62f, 18.60f)
        lineTo(14.73f, 18.63f)
        lineTo(14.73f, 20.10f)
        lineTo(15.00f, 20.13f)
        lineTo(15.31f, 20.35f)
        lineTo(15.58f, 20.93f)
        lineTo(15.45f, 21.64f)
        lineTo(15.21f, 21.91f)
        lineTo(14.86f, 22.07f)
        lineTo(8.98f, 22.04f)
        lineTo(8.53f, 21.64f)
        lineTo(8.40f, 20.93f)
        lineTo(8.69f, 20.32f)
        lineTo(9.24f, 20.10f)
        lineTo(9.24f, 18.63f)
        lineTo(3.51f, 18.63f)
        lineTo(2.69f, 18.32f)
        lineTo(2.09f, 17.71f)
        lineTo(1.74f, 17.00f)
        lineTo(1.64f, 16.42f)
        lineTo(1.64f, 4.14f)
        lineTo(1.72f, 3.68f)
        lineTo(2.06f, 2.88f)
        lineTo(2.43f, 2.46f)
        lineTo(2.90f, 2.12f)
        lineTo(3.51f, 1.93f)
        lineTo(19.59f, 1.93f)
        close()
        moveTo(14.36f, 7.67f)
        lineTo(14.63f, 8.65f)
        lineTo(14.68f, 10.77f)
        lineTo(14.89f, 12.64f)
        lineTo(15.10f, 13.44f)
        lineTo(15.52f, 14.18f)
        lineTo(13.76f, 14.18f)
        lineTo(13.25f, 12.74f)
        lineTo(13.52f, 12.18f)
        lineTo(13.60f, 11.69f)
        lineTo(13.41f, 11.14f)
        lineTo(13.10f, 10.86f)
        lineTo(13.23f, 10.28f)
        lineTo(13.20f, 9.70f)
        lineTo(13.04f, 9.27f)
        lineTo(12.51f, 8.84f)
        lineTo(12.09f, 8.84f)
        lineTo(11.78f, 8.99f)
        lineTo(11.46f, 9.48f)
        lineTo(11.38f, 10.04f)
        lineTo(10.64f, 10.04f)
        lineTo(10.46f, 9.30f)
        lineTo(9.98f, 8.93f)
        lineTo(9.61f, 8.96f)
        lineTo(9.29f, 9.24f)
        lineTo(9.14f, 9.97f)
        lineTo(9.24f, 10.50f)
        lineTo(9.50f, 11.02f)
        lineTo(9.19f, 11.48f)
        lineTo(9.14f, 12.06f)
        lineTo(9.50f, 12.80f)
        lineTo(9.50f, 13.57f)
        lineTo(9.29f, 14.18f)
        lineTo(8.45f, 14.18f)
        lineTo(8.77f, 13.78f)
        lineTo(8.92f, 13.14f)
        lineTo(8.92f, 12.09f)
        lineTo(8.69f, 9.85f)
        lineTo(8.77f, 8.56f)
        lineTo(9.16f, 7.27f)
        lineTo(9.72f, 6.51f)
        lineTo(10.30f, 6.11f)
        lineTo(10.98f, 5.89f)
        lineTo(11.88f, 5.86f)
        lineTo(12.59f, 5.98f)
        lineTo(13.15f, 6.20f)
        lineTo(13.70f, 6.60f)
        lineTo(14.13f, 7.12f)
        lineTo(14.36f, 7.64f)
        close()
        moveTo(10.67f, 12.71f)
        lineTo(10.98f, 12.80f)
        lineTo(11.41f, 12.74f)
        lineTo(11.91f, 12.46f)
        lineTo(12.65f, 11.79f)
        lineTo(11.85f, 12.21f)
        lineTo(11.17f, 12.43f)
        lineTo(10.64f, 12.37f)
        lineTo(9.90f, 12.00f)
        lineTo(10.22f, 12.40f)
        lineTo(10.67f, 12.68f)
        close()
        moveTo(3.33f, 13.01f)
        lineTo(3.33f, 16.30f)
        lineTo(3.64f, 16.66f)
        lineTo(20.33f, 16.66f)
        lineTo(20.65f, 16.30f)
        lineTo(20.65f, 4.27f)
        lineTo(20.33f, 3.90f)
        lineTo(3.56f, 3.93f)
        lineTo(3.33f, 4.27f)
        lineTo(3.33f, 12.98f)
        close()
        moveTo(11.78f, 10.31f)
        lineTo(11.85f, 9.94f)
        lineTo(12.09f, 9.76f)
        lineTo(12.38f, 9.82f)
        lineTo(12.57f, 10.10f)
        lineTo(12.54f, 10.71f)
        lineTo(12.28f, 11.05f)
        lineTo(12.78f, 11.23f)
        lineTo(13.04f, 11.66f)
        lineTo(12.96f, 11.97f)
        lineTo(12.62f, 12.34f)
        lineTo(11.56f, 13.14f)
        lineTo(10.96f, 13.29f)
        lineTo(10.43f, 12.98f)
        lineTo(9.77f, 12.25f)
        lineTo(9.66f, 12.00f)
        lineTo(9.72f, 11.54f)
        lineTo(10.19f, 11.08f)
        lineTo(9.74f, 10.47f)
        lineTo(9.74f, 10.10f)
        lineTo(9.93f, 9.79f)
        lineTo(10.17f, 9.76f)
        lineTo(10.40f, 9.91f)
        lineTo(10.51f, 10.77f)
        lineTo(10.88f, 10.59f)
        lineTo(11.25f, 10.59f)
        lineTo(11.85f, 10.83f)
        lineTo(11.78f, 10.34f)
        close()
    }
}.build()


/** The same size text as the other Nexus apps: decimal units (1 MB = 1 000 000 bytes) and a dot. */
fun formatBytes(value: Long): String = when {
    value < 1_000 -> "$value B"
    value < 1_000_000 -> String.format(Locale.US, "%.1f KB", value / 1e3)
    value < 1_000_000_000 -> String.format(Locale.US, "%.1f MB", value / 1e6)
    else -> String.format(Locale.US, "%.2f GB", value / 1e9)
}
