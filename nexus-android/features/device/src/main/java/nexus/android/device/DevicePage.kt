package nexus.android.device

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Battery0Bar
import androidx.compose.material.icons.filled.Battery3Bar
import androidx.compose.material.icons.filled.Battery5Bar
import androidx.compose.material.icons.filled.BatteryChargingFull
import androidx.compose.material.icons.filled.BatteryFull
import androidx.compose.material.icons.filled.Power
import androidx.compose.material.icons.filled.TabletAndroid
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import nexus.android.core.L
import nexus.android.ui.Card
import nexus.android.ui.Group
import nexus.android.ui.IconBadge
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle

/**
 * A confirmed device's own page, opened from its row on Devices, as a tile opens on the Mac and Windows: what it
 * is, its battery, its actions and permissions, and Remove and Block.
 */
@Composable
fun DevicePage(
    name: String,
    platform: String,
    status: String,
    card: DeviceCard?,
    find: @Composable () -> Unit,
    actions: @Composable () -> Unit,
    direct: (@Composable () -> Unit)?,
    connection: @Composable () -> Unit,
    permissions: @Composable () -> Unit,
    onRemove: () -> Unit,
    onBlock: () -> Unit,
) {
    var confirmingBlock by remember { mutableStateOf(false) }
    val facts = card?.details
    Page {
        item {
            Column(
                Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 4.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                IconBadge(glyph(platform, facts?.system.orEmpty(), name), active = card?.online == true, size = 72)
                Spacer(Modifier.height(4.dp))
                Text(name, style = MaterialTheme.typography.headlineSmall, textAlign = TextAlign.Center)
                Text(status, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                if (facts != null && facts.state != "none" && facts.percent >= 0) {
                    BatteryBadge(facts, Modifier.padding(top = 2.dp))
                }
            }
        }
        item { SectionTitle(L.t("Find device")) }
        item { find() }
        item {
            Note(
                if (card?.online == true) L.t("Plays a sound on this device so you can find it.")
                else L.t("The device has to be online to play a sound."),
            )
        }
        item { actions() }
        if (direct != null) {
            val card = direct
            item { card() }
        }
        item { SectionTitle(L.t("Connection")) }
        item { connection() }
        item { SectionTitle(L.t("Permissions")) }
        item { permissions() }
        item { SectionTitle(L.t("About this device")) }
        item {
            when {
                facts != null -> Group(4) { index ->
                    when (index) {
                        0 -> FactRow(L.t("Model"), modelHeadline(facts.model, name))
                        1 -> FactRow(L.t("Operating system"), facts.system)
                        2 -> FactRow(L.t("Battery"), batteryText(facts))
                        else -> FactRow(L.t("Updated"), stampOf(card.updated))
                    }
                }
                card?.online != true -> Card { Text(L.t("Details show up when the device is online."), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                card.shares -> Card { Text(L.t("Waiting for details."), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                else -> Card { Text(L.t("This device does not share its details."), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
        item {
            Row(
                Modifier.fillMaxWidth().padding(top = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                FilledTonalButton(onClick = onRemove, modifier = Modifier.weight(1f)) { Text(L.t("Remove")) }
                FilledTonalButton(
                    onClick = { confirmingBlock = true },
                    modifier = Modifier.weight(1f),
                    colors = ButtonDefaults.filledTonalButtonColors(
                        containerColor = MaterialTheme.colorScheme.errorContainer,
                        contentColor = MaterialTheme.colorScheme.onErrorContainer,
                    ),
                ) { Text(L.t("Block")) }
            }
        }
        item { Note(L.t("Remove forgets the confirmation: the device can ask again. Block keeps it off every tab until you unblock it.")) }
    }
    if (confirmingBlock) {
        AlertDialog(
            onDismissRequest = { confirmingBlock = false },
            title = { Text(L.f("Block %@?", name)) },
            text = { Text(L.t("It disappears from every tab and cannot connect again until you unblock it.")) },
            confirmButton = {
                TextButton(onClick = {
                    confirmingBlock = false
                    onBlock()
                }) { Text(L.t("Block"), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmingBlock = false }) { Text(L.t("Cancel")) } },
        )
    }
}

/** A label and its value on one line. The label keeps its width; a long value, such as a board name, wraps on the right. */
@Composable
private fun FactRow(label: String, value: String) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, style = MaterialTheme.typography.titleMedium, maxLines = 1, softWrap = false)
        Spacer(Modifier.width(16.dp))
        Text(
            value,
            modifier = Modifier.weight(1f),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium,
            textAlign = TextAlign.End,
        )
    }
}

/** This phone at the top of Devices: its model and system, with its battery. */
fun LazyListScope.thisPhoneItem(name: String, facts: DeviceFacts, tablet: Boolean = false) {
    item { SectionTitle(L.t(if (tablet) "This tablet" else "This phone")) }
    item {
        Card {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                IconBadge(if (tablet) Icons.Filled.TabletAndroid else glyph("android", facts.system, facts.model))
                Column(Modifier.weight(1f)) {
                    Text(name.ifBlank { facts.model }, style = MaterialTheme.typography.titleMedium)
                    Text(
                        listOf(facts.model, facts.system).filter { it.isNotBlank() }.joinToString(" · "),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
                BatteryBadge(facts)
            }
        }
    }
}

/**
 * The battery in a device row: a small battery and the percentage, as on the Mac and Windows tiles. A computer
 * without a battery shows a plug; nothing shows while the level is unknown.
 */
@Composable
fun BatteryBadge(facts: DeviceFacts, modifier: Modifier = Modifier) {
    if (facts.state == "none") {
        Icon(Icons.Filled.Power, contentDescription = L.t("No battery"), tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = modifier.size(18.dp))
        return
    }
    if (facts.percent < 0) return
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        Icon(batteryIcon(facts), contentDescription = null, tint = batteryTint(facts), modifier = Modifier.size(18.dp))
        Box(Modifier.width(1.dp))
        Text("${facts.percent}%", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelLarge)
    }
}

/** The battery symbol for a level, filled as far as the battery is. */
fun batteryIcon(facts: DeviceFacts): ImageVector = when {
    facts.state == "charging" || facts.state == "full" -> Icons.Filled.BatteryChargingFull
    facts.percent > 75 -> Icons.Filled.BatteryFull
    facts.percent > 40 -> Icons.Filled.Battery5Bar
    facts.percent > 15 -> Icons.Filled.Battery3Bar
    else -> Icons.Filled.Battery0Bar
}
