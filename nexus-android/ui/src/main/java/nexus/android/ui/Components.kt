package nexus.android.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.WifiTethering
import androidx.compose.runtime.getValue
import androidx.compose.ui.draw.alpha
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import nexus.android.core.L

/**
 * One scrolling page. Everything on a tab goes in here, so a growing list (transfers, history) pushes the rest
 * down and the page scrolls, instead of drawing over it.
 */
@Composable
fun Page(modifier: Modifier = Modifier, state: LazyListState = rememberLazyListState(), content: LazyListScope.() -> Unit) {
    LazyColumn(
        modifier = modifier.fillMaxSize(),
        state = state,
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
        content = content,
    )
}

/** A heading over a group, in the primary colour like the system Settings. */
@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.titleMedium,
        fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.primary,
        modifier = modifier.padding(start = 8.dp, top = 12.dp),
    )
}

/** A line of help under or over a group. */
@Composable
fun Note(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = modifier.padding(horizontal = 8.dp),
    )
}

/** Big corners on the outside of a group, small ones between its rows: the Material 3 Expressive list look. */
fun groupShape(index: Int, count: Int): Shape {
    val big = 24.dp
    val small = 6.dp
    val top = if (index == 0) big else small
    val bottom = if (index == count - 1) big else small
    return RoundedCornerShape(topStart = top, topEnd = top, bottomStart = bottom, bottomEnd = bottom)
}

/** Rows that belong together, each on its own tonal surface with a small gap. */
@Composable
fun Group(count: Int, modifier: Modifier = Modifier, row: @Composable (Int) -> Unit) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        for (index in 0 until count) {
            Surface(shape = groupShape(index, count), color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
                row(index)
            }
        }
    }
}

/** One card on its own. */
@Composable
fun Card(modifier: Modifier = Modifier, selected: Boolean = false, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Surface(
        shape = MaterialTheme.shapes.large,
        color = if (selected) scheme.secondaryContainer else scheme.surfaceContainer,
        modifier = modifier
            .fillMaxWidth()
            .clip(MaterialTheme.shapes.large)
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier),
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp), content = content)
    }
}

/** A list row: icon, title, detail, and something on the right. */
@Composable
fun ItemRow(
    title: String,
    detail: String? = null,
    icon: ImageVector? = null,
    active: Boolean = false,
    /** Green or grey dot on the icon. Null leaves the icon without one, as for a row that is not a device. */
    online: Boolean? = null,
    /** An online device that still waits for confirmation: its dot is orange, not green. */
    pending: Boolean = false,
    onClick: (() -> Unit)? = null,
    onLongClick: (() -> Unit)? = null,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    val modifier = when {
        onLongClick != null -> Modifier.combinedClickable(onClick = onClick ?: {}, onLongClick = onLongClick)
        onClick != null -> Modifier.clickable(onClick = onClick)
        else -> Modifier
    }
    ListItem(
        headlineContent = { Text(title, style = MaterialTheme.typography.titleMedium) },
        supportingContent = detail?.let { { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) } },
        leadingContent = leading ?: icon?.let { { MarkedIcon(it, active, online, pending) } },
        trailingContent = trailing,
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
        modifier = modifier,
    )
}

/** A row with a switch. The whole row toggles it. */
@Composable
fun ToggleRow(title: String, detail: String?, checked: Boolean, enabled: Boolean = true, icon: ImageVector? = null, onChange: (Boolean) -> Unit) {
    ItemRow(
        title = title,
        detail = detail,
        icon = icon,
        active = checked,
        onClick = if (enabled) ({ onChange(!checked) }) else null,
        trailing = { Switch(checked = checked, onCheckedChange = onChange, enabled = enabled) },
    )
}

/** The platform icon, with a presence dot when this row is a device. */
@Composable
private fun MarkedIcon(icon: ImageVector, active: Boolean, online: Boolean?, pending: Boolean) {
    if (online == null) {
        IconBadge(icon, active)
        return
    }
    Box {
        IconBadge(icon, active)
        StatusDot(online, Modifier.align(Alignment.BottomEnd), pending)
    }
}

/** Green when the device answers on the network, grey when it is away. Same mark as on iPhone. */
@Composable
fun StatusDot(online: Boolean, modifier: Modifier = Modifier, pending: Boolean = false) {
    val label = if (pending && online) L.t("Waiting for confirmation") else if (online) L.t("Online") else L.t("Offline")
    Box(
        modifier
            .size(12.dp)
            .semantics { contentDescription = label }
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceContainer),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(8.dp)
                .clip(CircleShape)
                .background(if (!online) MaterialTheme.colorScheme.onSurfaceVariant else if (pending) PendingOrange else OnlineGreen),
        )
    }
}

val OnlineGreen = Color(0xFF34C759)
val PendingOrange = Color(0xFFFF9500)

/** A row that opens a page: icon, title, an optional count, and a chevron. */
@Composable
fun NavRow(title: String, icon: ImageVector, count: Int? = null, detail: String? = null, badge: Int = 0, onClick: () -> Unit) {
    ItemRow(
        title = title,
        detail = detail,
        icon = icon,
        onClick = onClick,
        trailing = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (count != null) {
                    Text("$count", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                // Something here waits for the person, such as a device to confirm: the red count says how many.
                if (badge > 0) {
                    androidx.compose.material3.Badge { Text("$badge") }
                }
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
    )
}

/** The waves that breathe while Nexus looks for new devices, with the line beside them. */
@Composable
fun ScanningRow(text: String) {
    val pulse = rememberInfiniteTransition(label = "scan")
    val alpha by pulse.animateFloat(
        initialValue = 0.35f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(900), RepeatMode.Reverse),
        label = "alpha",
    )
    Surface(shape = MaterialTheme.shapes.large, color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.WifiTethering, contentDescription = null, tint = OnlineGreen, modifier = Modifier.size(26.dp).alpha(alpha))
            Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
        }
    }
}

/** A bar that follows the microphone: how loud the phone hears it right now, from 0 to 1. */
@Composable
fun LevelBar(level: Float, modifier: Modifier = Modifier) {
    val shown by animateFloatAsState(level.coerceIn(0f, 1f), animationSpec = tween(90), label = "level")
    val scheme = MaterialTheme.colorScheme
    Box(
        modifier
            .fillMaxWidth()
            .height(8.dp)
            .clip(RoundedCornerShape(4.dp))
            .background(scheme.secondaryContainer),
    ) {
        Box(
            Modifier
                .fillMaxWidth(shown)
                .height(8.dp)
                .clip(RoundedCornerShape(4.dp))
                .background(if (shown > 0.85f) PendingOrange else OnlineGreen),
        )
    }
}

/** A round tonal badge for a row icon. It fills in while the thing it stands for is on. */
@Composable
fun IconBadge(icon: ImageVector, active: Boolean = false, size: Int = 44) {
    val scheme = MaterialTheme.colorScheme
    Box(
        Modifier
            .size(size.dp)
            .clip(CircleShape)
            .background(if (active) scheme.primary else scheme.secondaryContainer),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = null, tint = if (active) scheme.onPrimary else scheme.onSecondaryContainer, modifier = Modifier.size((size / 2).dp))
    }
}

/** A status line that slides in and out: what just happened, or what went wrong. */
@Composable
fun Banner(text: String?, error: Boolean = false) {
    AnimatedVisibility(visible = !text.isNullOrBlank(), enter = expandVertically() + fadeIn(), exit = shrinkVertically() + fadeOut()) {
        val scheme = MaterialTheme.colorScheme
        Surface(
            shape = MaterialTheme.shapes.large,
            color = if (error) scheme.errorContainer else scheme.secondaryContainer,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    if (error) Icons.Outlined.ErrorOutline else Icons.Outlined.Info,
                    contentDescription = null,
                    tint = if (error) scheme.onErrorContainer else scheme.onSecondaryContainer,
                )
                Text(L.t(text.orEmpty()), color = if (error) scheme.onErrorContainer else scheme.onSecondaryContainer, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}

/** What a page shows when it has nothing yet: a big icon and one or two lines. */
@Composable
fun Empty(icon: ImageVector, title: String, detail: String? = null) {
    Column(
        Modifier
            .fillMaxWidth()
            .padding(vertical = 24.dp, horizontal = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        IconBadge(icon, size = 64)
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (detail != null) {
            Text(
                detail,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
        }
    }
}

/**
 * A camera or microphone a computer can use: its name, Connected or Not connected under it, and Stop on the
 * right, which lights up while a computer is connected. Extra content (the microphone level) goes underneath.
 */
@Composable
fun CaptureCard(
    icon: ImageVector,
    title: String,
    on: Boolean,
    connected: Boolean,
    onStop: () -> Unit,
    /** What went wrong last, shown under the state. The usual lines (Connected., Starting…) are left out. */
    note: String? = null,
    extra: @Composable ColumnScope.() -> Unit = {},
) {
    Card {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            IconBadge(icon, active = on, size = 48)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(L.t(title), style = MaterialTheme.typography.titleMedium)
                Text(
                    if (connected) L.t("Connected") else L.t("Not connected"),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
                if (note != null && note !in CaptureLines.usual) {
                    Text(L.t(note), color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
            }
            if (connected) {
                Button(onClick = onStop) { Text(L.t("Stop")) }
            } else {
                OutlinedButton(onClick = onStop, enabled = false) { Text(L.t("Stop")) }
            }
        }
        extra()
    }
}

/** The everyday state lines a capture keeps. The cards already say these with Connected or Not connected. */
object CaptureLines {
    val usual = setOf("Not connected.", "Connected.", "Starting…", "Waiting for a PC.", "Stopped.")
}
