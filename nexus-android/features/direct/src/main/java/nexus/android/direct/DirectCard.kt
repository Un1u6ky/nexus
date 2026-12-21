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

@Composable
fun DirectCard(direct: Direct, devices: List<NexusDevice>, start: (UUID) -> Unit) {
    val available = devices.filter(::eligible)
    if (Build.VERSION.SDK_INT < 29 || (available.isEmpty() && !direct.running && direct.status == null)) return
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(L.t("Nexus Direct"))
            direct.status?.let { Text(L.t(it)) }
            if (!direct.running) {
                available.forEach { peer ->
                    FilledTonalButton(onClick = { start(peer.id) }) { Text(L.f("Connect to %@", peer.name)) }
                }
            }
            if (direct.running || direct.status != null) {
                TextButton(onClick = { direct.stop() }) {
                    Text(L.t(if (direct.running) "Stop" else "Close"))
                }
            }
        }
    }
}

@Composable
fun DirectConsent(direct: Direct) {
    val request = direct.consent ?: return
    androidx.compose.material3.AlertDialog(
        onDismissRequest = { direct.decide(false) },
        title = { Text(L.t("Nexus Direct")) },
        text = { Text(L.f("Allow %@ to connect through Nexus Direct?", request.name)) },
        confirmButton = { TextButton(onClick = { direct.decide(true) }) { Text(L.t("Connect")) } },
        dismissButton = { TextButton(onClick = { direct.decide(false) }) { Text(L.t("Cancel")) } }
    )
}
