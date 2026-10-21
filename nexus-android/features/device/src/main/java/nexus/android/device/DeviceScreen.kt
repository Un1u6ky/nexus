package nexus.android.device

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

data class DeviceFacts(val model: String, val system: String, val percent: Int, val state: String)

data class DeviceCard(val name: String, val shares: Boolean, val details: DeviceFacts?)

fun phoneFacts(context: Context): DeviceFacts {
    val manager = context.getSystemService(BatteryManager::class.java)
    val raw = manager?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: Int.MIN_VALUE
    val percent = if (raw in 0..100) raw else -1
    val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
    val state = when (status) {
        BatteryManager.BATTERY_STATUS_CHARGING -> "charging"
        BatteryManager.BATTERY_STATUS_FULL -> "full"
        BatteryManager.BATTERY_STATUS_DISCHARGING, BatteryManager.BATTERY_STATUS_NOT_CHARGING ->
            if (percent < 0) "none" else "unplugged"
        else -> "none"
    }
    val model = Build.MODEL?.ifBlank { "Android" } ?: "Android"
    return DeviceFacts(model, "Android ${Build.VERSION.RELEASE}", percent, state)
}

@Composable
fun DeviceScreen(localName: String, local: DeviceFacts, peers: List<DeviceCard>) {
    Column(
        Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Model, system, and battery of this phone and of trusted devices nearby.")
        Card(localName, "This phone", local)
        if (peers.isEmpty()) {
            Text("No trusted device is nearby.")
        } else {
            peers.forEach { peer ->
                if (peer.details != null) {
                    Card(peer.name, null, peer.details)
                } else if (!peer.shares) {
                    Text("${peer.name}: This device does not share its details.")
                } else {
                    Text("${peer.name}: Waiting for details.")
                }
            }
        }
    }
}

@Composable
private fun Card(name: String, caption: String?, facts: DeviceFacts) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(name)
        if (caption != null) Text(caption)
        Text(facts.model)
        Text(facts.system)
        Text(battery(facts))
    }
}

private fun battery(facts: DeviceFacts): String = when (facts.state) {
    "none" -> "No battery"
    "charging" -> "${facts.percent}% · charging"
    "full" -> "${facts.percent}% · full"
    else -> if (facts.percent < 0) "Battery unknown" else "${facts.percent}%"
}
