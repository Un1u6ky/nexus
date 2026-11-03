package nexus.android.device

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.DesktopWindows
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.PhoneIphone
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import java.text.DateFormat
import java.util.Date

data class DeviceFacts(val model: String, val system: String, val percent: Int, val state: String)

data class DeviceCard(
    val name: String,
    val platform: String,
    val online: Boolean,
    val shares: Boolean,
    val details: DeviceFacts?,
    val updated: Long,
)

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
    return DeviceFacts(marketedModel(context), "Android ${Build.VERSION.RELEASE}", percent, state)
}

/** A Xiaomi code such as 23030RAC7Y is not the name printed on the box. */
fun productCode(value: String): Boolean {
    val text = value.trim()
    if (text.length < 5 || text.any { it.isWhitespace() }) return false
    if (!text.any { it.isDigit() }) return false
    return text.all { it.isLetterOrDigit() || it == '-' || it == '_' }
}

fun modelHeadline(model: String, name: String): String {
    if (productCode(model) && name.isNotBlank() && !productCode(name)) return name
    if (model.isNotBlank()) return model
    return name.ifBlank { "Android" }
}

private fun marketedModel(context: Context): String {
    val code = Build.MODEL?.trim().orEmpty().ifBlank { "Android" }
    val named = marketNames(context).firstOrNull { it.isNotBlank() && !productCode(it) }.orEmpty()
    return modelHeadline(code, named)
}

private fun marketNames(context: Context): List<String> {
    val names = ArrayList<String>()
    for (key in arrayOf(
        "ro.product.marketname",
        "ro.product.vendor.marketname",
        "ro.product.odm.marketname",
        "ro.product.product.marketname",
        "ro.product.system.marketname",
        "ro.product.bootimage.marketname",
    )) {
        val value = systemProperty(key)
        if (value.isNotBlank()) names.add(value.trim())
    }
    val stored = Settings.Global.getString(context.contentResolver, "device_name")
        ?: Settings.Secure.getString(context.contentResolver, "bluetooth_name")
    if (!stored.isNullOrBlank()) names.add(stored.trim())
    return names
}

private fun systemProperty(key: String): String {
    return try {
        val cls = Class.forName("android.os.SystemProperties")
        val method = cls.getMethod("get", String::class.java, String::class.java)
        method.invoke(null, key, "") as? String ?: ""
    } catch (_: Throwable) {
        ""
    }
}

@Composable
fun DeviceScreen(localName: String, local: DeviceFacts, peers: List<DeviceCard>) {
    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            "Model, system, and battery of this phone and of trusted devices nearby.",
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        FactCard(local.model, "This phone", "android", local, System.currentTimeMillis(), localName)
        if (peers.isEmpty()) {
            Text("No trusted device is nearby.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            peers.forEach { peer ->
                when {
                    peer.details != null -> FactCard(
                        peer.details.model,
                        caption(peer.name, peer.details.model),
                        peer.platform.ifBlank { peer.details.system },
                        peer.details,
                        peer.updated,
                        peer.name,
                    )
                    peer.shares && peer.online -> NoteCard(peer.name, peer.platform, "Waiting for details.")
                    peer.online -> NoteCard(peer.name, peer.platform, "This device does not share its details.")
                    else -> NoteCard(peer.name, peer.platform, "Offline")
                }
            }
        }
    }
}

private fun caption(name: String, model: String): String? = if (name.isNotBlank() && name != model) name else null

@Composable
private fun FactCard(model: String, caption: String?, platform: String, facts: DeviceFacts, updated: Long, fallbackName: String) {
    Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val headline = modelHeadline(model, fallbackName)
            val secondary = when {
                !caption.isNullOrBlank() && caption != headline -> caption
                fallbackName.isNotBlank() && fallbackName != headline && fallbackName != model -> fallbackName
                model.isNotBlank() && model != headline && !productCode(model) -> model
                else -> null
            }
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    glyph(platform, facts.system, headline),
                    contentDescription = null,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.16f))
                        .padding(10.dp),
                    tint = MaterialTheme.colorScheme.primary,
                )
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(headline, style = MaterialTheme.typography.titleMedium)
                    if (!secondary.isNullOrBlank()) {
                        Text(secondary, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(facts.system, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            BatteryLine(facts, updated)
        }
    }
}

@Composable
private fun NoteCard(name: String, platform: String, message: String) {
    Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(
                glyph(platform, "", name),
                contentDescription = null,
                modifier = Modifier
                    .size(44.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.16f))
                    .padding(10.dp),
                tint = MaterialTheme.colorScheme.primary,
            )
            Column {
                Text(name, style = MaterialTheme.typography.titleMedium)
                Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun BatteryLine(facts: DeviceFacts, updated: Long) {
    val tint = batteryTint(facts)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (facts.state == "none") {
            Text("No battery", color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            Box(
                Modifier
                    .width(64.dp)
                    .height(6.dp)
                    .clip(RoundedCornerShape(3.dp))
                    .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.12f)),
            ) {
                val fraction = (facts.percent.coerceIn(0, 100)) / 100f
                Box(
                    Modifier
                        .fillMaxWidth(fraction)
                        .height(6.dp)
                        .background(tint),
                )
            }
            Text(battery(facts), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        }
        Text("Updated ${stamp(updated)}", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    }
}

private fun stamp(millis: Long): String = DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(millis))

private fun batteryTint(facts: DeviceFacts): Color {
    if (facts.state == "charging" || facts.state == "full") return Color(0xFF1B8A3E)
    if (facts.percent <= 20) return Color(0xFFC4382D)
    if (facts.percent <= 40) return Color(0xFFD17A12)
    return Color(0xFF1B8A3E)
}

private fun battery(facts: DeviceFacts): String = when (facts.state) {
    "none" -> "No battery"
    "charging" -> if (facts.percent < 0) "Charging" else "${facts.percent}% · charging"
    "full" -> if (facts.percent < 0) "Full" else "${facts.percent}% · full"
    else -> if (facts.percent < 0) "Battery unknown" else "${facts.percent}%"
}

private fun glyph(platform: String, system: String, model: String): ImageVector {
    val text = "$platform $system $model".lowercase()
    return when {
        "android" in text -> Icons.Filled.Smartphone
        "iphone" in text || "ios" in text -> Icons.Filled.PhoneIphone
        "mac" in text -> Icons.Filled.Laptop
        "windows" in text -> Icons.Filled.DesktopWindows
        else -> Icons.Filled.Devices
    }
}
