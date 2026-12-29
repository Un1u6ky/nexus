package nexus.android.direct

import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Card
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.UUID
import nexus.android.core.L
import nexus.android.core.NexusDevice

/** Whether the device page has a Nexus Direct card to show for this device. */
fun showsDirectCard(direct: Direct, device: NexusDevice?): Boolean {
    if (Build.VERSION.SDK_INT < 29 || device == null) return false
    val id = device.id
    return (direct.running && direct.activePeer() == id) ||
        (!direct.running && direct.status != null && direct.statusPeerId() == id) ||
        (!direct.running && eligible(device))
}

@Composable
fun DirectCard(direct: Direct, device: NexusDevice?, start: (UUID) -> Unit) {
    if (!showsDirectCard(direct, device) || device == null) return
    val id = device.id
    val active = direct.running && direct.activePeer() == id
    val failed = !direct.running && direct.status != null && direct.statusPeerId() == id
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(L.t("Nexus Direct"))
            if (active || failed) direct.status?.let { Text(L.t(it)) }
            if (!direct.running && !failed) {
                FilledTonalButton(onClick = { start(id) }) { Text(L.f("Connect to %@", device.name)) }
            }
            if (active || failed) {
                TextButton(onClick = { direct.stop() }) {
                    Text(L.t(if (active) "Stop" else "Close"))
                }
            }
        }
    }
}

@Composable
fun DirectConsent(direct: Direct, approve: () -> Unit) {
    val request = direct.consent ?: return
    androidx.compose.material3.AlertDialog(
        onDismissRequest = { direct.decide(false) },
        title = { Text(L.t("Nexus Direct")) },
        text = { Text(L.f("Allow %@ to connect through Nexus Direct?", request.name)) },
        confirmButton = { TextButton(onClick = approve) { Text(L.t("Connect")) } },
        dismissButton = { TextButton(onClick = { direct.decide(false) }) { Text(L.t("Cancel")) } }
    )
}
