package nexus.android.device

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.dp
import nexus.android.core.ConnectionQuality
import nexus.android.core.L
import nexus.android.core.NexusClient
import nexus.android.ui.Card

/** Route, measured latency and the button that pings the device on its page. */
@Composable
fun ConnectionQualityCard(
    quality: ConnectionQuality?,
    online: Boolean,
    checking: Boolean,
    failed: Boolean,
    check: () -> Unit,
) {
    Card {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(connectionSummary(quality), color = MaterialTheme.colorScheme.onSurfaceVariant)
                val resumes = quality?.resumes ?: 0
                if (resumes > 0) {
                    Text(
                        L.f("Resumed transfers: %lld", resumes),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (failed) {
                    Text(
                        L.t("Could not measure the connection."),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            }
            FilledTonalButton(onClick = check, enabled = online && !checking) {
                Text(L.t(if (checking) "Checking…" else "Check connection"))
            }
        }
    }
}

/** The link in use and the last ping, or "Not connected" before discovery finds a route. */
fun connectionSummary(quality: ConnectionQuality?): String {
    if (quality == null) return L.t("Not connected")
    val link = when {
        quality.direct || quality.route == NexusClient.DirectPlan.CONNECTED -> L.t("Nexus Direct")
        quality.route == NexusClient.DirectPlan.LAN -> L.t("LAN")
        else -> L.t("Not connected")
    }
    if (quality.rttMs < 0) return link
    return link + " · " + L.f("%lld ms", quality.rttMs)
}
