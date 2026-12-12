package nexus.android.sound

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CastConnected
import androidx.compose.material.icons.filled.Check
import androidx.compose.foundation.layout.size
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material.icons.filled.Speaker
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.UUID
import nexus.android.core.L
import nexus.android.ui.Card
import nexus.android.ui.IconBadge

data class SoundPeer(val id: UUID, val name: String, val ready: Boolean = true)

/** Sound a computer plays on this phone. The computer starts it; the phone can stop it. */
@Composable
fun ComputerSoundCard(playing: Boolean, source: String?, detail: String?, onStop: () -> Unit) {
    Card {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            IconBadge(Icons.Filled.Speaker, active = playing, size = 52)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(L.t("Computer sound"), style = MaterialTheme.typography.titleMedium)
                Text(
                    when {
                        playing && source != null -> L.f("Playing the sound of %@.", source)
                        detail != null -> L.t(detail)
                        else -> L.t("Not playing.")
                    },
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            if (playing) OutlinedButton(onClick = onStop) { Text(L.t("Stop")) }
        }
    }
}

/**
 * This phone's own sound on a computer, in one card: which computer, Start sending with its button on the right,
 * and Mute this phone while sending. Android asks before it starts.
 */
@Composable
fun PhoneSoundCard(
    supported: Boolean,
    sending: Boolean,
    computers: List<SoundPeer>,
    target: UUID?,
    onTarget: (UUID) -> Unit,
    muteWhileSending: Boolean,
    onMute: (Boolean) -> Unit,
    onStart: () -> Unit,
    onStop: () -> Unit,
    sendingElsewhere: Boolean = false,
    exactTarget: Boolean = false,
) {
    val chosen = computers.firstOrNull { it.id == target } ?: computers.firstOrNull().takeUnless { exactTarget }
    Card {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            IconBadge(Icons.Filled.CastConnected, active = sending, size = 48)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(L.t("Phone sound on a computer"), style = MaterialTheme.typography.titleMedium)
                when {
                    !supported -> L.t("Needs Android 10 or newer.")
                    computers.isEmpty() -> L.t("No trusted computer that plays phone sound is nearby.")
                    sending && !sendingElsewhere && chosen != null -> L.f("Sending to %@", chosen.name)
                    exactTarget && chosen?.ready != true -> L.t("Not connected.")
                    else -> null
                }?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
            }
            if (supported && computers.isNotEmpty()) {
                if (sending) {
                    OutlinedButton(onClick = onStop, enabled = !sendingElsewhere) { Text(L.t("Stop")) }
                } else {
                    Button(onClick = onStart, enabled = chosen?.ready == true) { Text(L.t("Start")) }
                }
            }
        }
        if (supported && computers.isNotEmpty()) {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                computers.forEach { peer ->
                    FilterChip(
                        selected = peer.id == chosen?.id,
                        onClick = { onTarget(peer.id) },
                        enabled = !sending,
                        label = { Text(peer.name) },
                        leadingIcon = if (peer.id == chosen?.id) {
                            { Icon(Icons.Filled.Check, contentDescription = null, modifier = Modifier.size(FilterChipDefaults.IconSize)) }
                        } else {
                            null
                        },
                    )
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(L.t("Mute this phone while sending"), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
                Switch(checked = muteWhileSending, onCheckedChange = onMute)
            }
        }
    }
}
