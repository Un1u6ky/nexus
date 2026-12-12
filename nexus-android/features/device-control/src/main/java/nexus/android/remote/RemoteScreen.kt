package nexus.android.remote

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeDown
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.Bedtime
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material.icons.filled.DesktopAccessDisabled
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.outlined.SettingsRemote
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import java.util.UUID
import nexus.android.core.ControlState
import nexus.android.core.FeatureName
import nexus.android.core.L
import nexus.android.ui.Banner
import nexus.android.ui.Card
import nexus.android.ui.Empty
import nexus.android.ui.Note
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle

data class RemotePeer(val id: UUID, val name: String, val trackpad: Boolean = false)

object RemoteText {
    /** "40 %" or "40 % · muted" under the volume slider. */
    fun volume(state: ControlState?): String? {
        val level = state?.volume ?: return null
        val percent = L.f("%lld %", Math.round(level * 100))
        return if (state.muted == true) L.f("%@ · muted", percent) else percent
    }

    /** A computer that sent no state yet allows everything; one that did lists what it can do. */
    fun can(state: ControlState?, action: String): Boolean = state?.actions?.contains(action) ?: true

    /** Shut down only once the computer said it can: an older one refuses the command. */
    fun canShutDown(state: ControlState?): Boolean = state?.actions?.contains("shutdown") == true
}

/** The Remote tab: this phone controls a trusted computer. Nothing here controls the phone itself. */
@Composable
fun RemoteScreen(
    computers: List<RemotePeer>,
    selection: UUID?,
    onSelect: (UUID) -> Unit,
    state: ControlState?,
    error: String?,
    command: (String, String, Double?) -> Unit,
    refresh: () -> Unit,
    openTrackpad: (UUID) -> Unit,
    showControls: Boolean,
    showTrackpad: Boolean,
) {
    if (!showControls && !showTrackpad) return
    val chosen = computers.firstOrNull { it.id == (selection ?: computers.firstOrNull()?.id) }
    LaunchedEffect(chosen?.id) { if (chosen != null) refresh() }
    var volume by remember { mutableFloatStateOf(0.5f) }
    var dragging by remember { mutableStateOf(false) }
    LaunchedEffect(state?.volume) { val level = state?.volume; if (level != null && !dragging) volume = level.toFloat() }
    var askShutDown by remember { mutableStateOf(false) }
    if (showControls && askShutDown && chosen != null) {
        AlertDialog(
            onDismissRequest = { askShutDown = false },
            title = { Text(L.f("Shut down %@?", chosen.name)) },
            text = { Text(L.t("Apps on the computer may ask to save first. Nexus on it stops until it is turned on again.")) },
            confirmButton = {
                TextButton(onClick = {
                    askShutDown = false
                    command(FeatureName.DEVICE_CONTROL, "shutdown", null)
                }) { Text(L.t("Shut down")) }
            },
            dismissButton = { TextButton(onClick = { askShutDown = false }) { Text(L.t("Cancel")) } },
        )
    }
    Page {
        if (computers.isEmpty()) {
            item {
                Empty(
                    Icons.Outlined.SettingsRemote,
                    L.t("No trusted computer with a remote is nearby."),
                    L.t("A computer with Nexus open shows here. Turn on Remote control on the computer first."),
                )
            }
            return@Page
        }
        item {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                computers.forEach { peer ->
                    val picked = peer.id == chosen?.id
                    FilterChip(
                        selected = picked,
                        onClick = { onSelect(peer.id) },
                        label = { Text(peer.name) },
                        leadingIcon = if (picked) {
                            { Icon(Icons.Filled.Check, contentDescription = null, modifier = Modifier.size(FilterChipDefaults.IconSize)) }
                        } else {
                            null
                        },
                    )
                }
            }
        }
        if (chosen == null) {
            item { Note(L.t("Not connected.")) }
            return@Page
        }
        if (showTrackpad && chosen.trackpad) item {
            FilledTonalButton(onClick = { openTrackpad(chosen.id) }, modifier = Modifier.fillMaxWidth()) {
                Text(L.t("Trackpad"))
            }
        }
        if (!showControls) {
            if (!chosen.trackpad) item { Note(L.t("Trackpad is unavailable on this computer.")) }
            return@Page
        }
        item { Banner(error, error = true) }
        item { SectionTitle(L.t("Media")) }
        item {
            Card {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                    Round(Icons.Filled.SkipPrevious, L.t("Previous")) { command(FeatureName.MEDIA_CONTROL, "previous", null) }
                    FilledIconButton(
                        onClick = { command(FeatureName.MEDIA_CONTROL, "play-pause", null) },
                        modifier = Modifier.size(88.dp),
                        shape = MaterialTheme.shapes.extraLarge,
                    ) {
                        Row {
                            Icon(Icons.Filled.PlayArrow, contentDescription = L.t("Play or pause"), modifier = Modifier.size(32.dp))
                            Icon(Icons.Filled.Pause, contentDescription = null, modifier = Modifier.size(32.dp))
                        }
                    }
                    Round(Icons.Filled.SkipNext, L.t("Next")) { command(FeatureName.MEDIA_CONTROL, "next", null) }
                }
            }
        }
        item { SectionTitle(L.t("Volume")) }
        item {
            Card {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Round(Icons.AutoMirrored.Filled.VolumeDown, L.t("Volume down")) { command(FeatureName.DEVICE_CONTROL, "volume-down", null) }
                    Slider(
                        value = volume,
                        onValueChange = { dragging = true; volume = it },
                        onValueChangeFinished = { dragging = false; command(FeatureName.DEVICE_CONTROL, "set-volume", volume.toDouble()) },
                        enabled = RemoteText.can(state, "set-volume"),
                        modifier = Modifier.weight(1f),
                    )
                    Round(Icons.AutoMirrored.Filled.VolumeUp, L.t("Volume up")) { command(FeatureName.DEVICE_CONTROL, "volume-up", null) }
                }
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text(
                        RemoteText.volume(state) ?: "",
                        modifier = Modifier.weight(1f).padding(start = 8.dp),
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    val muted = state?.muted == true
                    FilledTonalButton(
                        onClick = { command(FeatureName.DEVICE_CONTROL, "mute", null) },
                        enabled = RemoteText.can(state, "mute"),
                    ) {
                        Icon(
                            if (muted) Icons.AutoMirrored.Filled.VolumeUp else Icons.AutoMirrored.Filled.VolumeOff,
                            contentDescription = null,
                            modifier = Modifier.size(ButtonDefaults.IconSize),
                        )
                        Text(if (muted) L.t("Unmute") else L.t("Mute"), modifier = Modifier.padding(start = 8.dp))
                    }
                }
            }
        }
        item { SectionTitle(L.t("Computer")) }
        item {
            Card {
                // Three in a row keep "Lock" on one line; Shut down goes apart at the bottom, where it is not hit by chance.
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
                    Tile(Icons.Filled.Lock, L.t("Lock"), RemoteText.can(state, "lock"), Modifier.weight(1f)) { command(FeatureName.DEVICE_CONTROL, "lock", null) }
                    Tile(Icons.Filled.DesktopAccessDisabled, L.t("Display off"), RemoteText.can(state, "display-sleep"), Modifier.weight(1f)) { command(FeatureName.DEVICE_CONTROL, "display-sleep", null) }
                    Tile(Icons.Filled.Bedtime, L.t("Sleep"), RemoteText.can(state, "sleep"), Modifier.weight(1f)) { command(FeatureName.DEVICE_CONTROL, "sleep", null) }
                }
                OutlinedButton(
                    onClick = { askShutDown = true },
                    enabled = RemoteText.canShutDown(state),
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                ) {
                    Icon(Icons.Filled.PowerSettingsNew, contentDescription = null, modifier = Modifier.size(ButtonDefaults.IconSize))
                    Text(L.t("Shut down"), modifier = Modifier.padding(start = 8.dp))
                }
            }
        }
    }
}

@Composable
private fun Round(icon: ImageVector, label: String, action: () -> Unit) {
    FilledTonalIconButton(onClick = action, modifier = Modifier.size(48.dp)) {
        Icon(icon, contentDescription = label)
    }
}

/** A square button with its name under it. Three share a row equally, and a long Russian name wraps. */
@Composable
private fun Tile(icon: ImageVector, label: String, enabled: Boolean, modifier: Modifier = Modifier, action: () -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp), modifier = modifier) {
        FilledTonalIconButton(
            onClick = action,
            enabled = enabled,
            modifier = Modifier.size(64.dp),
            shape = MaterialTheme.shapes.large,
            colors = IconButtonDefaults.filledTonalIconButtonColors(),
        ) {
            Icon(icon, contentDescription = null)
        }
        Text(
            label,
            style = MaterialTheme.typography.labelMedium,
            textAlign = TextAlign.Center,
            maxLines = 2,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}
