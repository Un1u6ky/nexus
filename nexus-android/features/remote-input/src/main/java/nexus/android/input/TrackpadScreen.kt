package nexus.android.input

import android.app.Activity
import android.content.Context
import android.content.pm.ActivityInfo
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import nexus.android.core.L
import org.json.JSONObject

@Composable
fun TrackpadScreen(ready: Boolean, spaces: Boolean, zoom: Boolean, windowSwitcher: Boolean, error: String?, send: (JSONObject) -> Unit, retry: () -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val view = LocalView.current
    val prefs = remember { context.getSharedPreferences("trackpad", Context.MODE_PRIVATE) }
    var buttons by remember { mutableStateOf(prefs.getBoolean("buttons", true)) }
    var swap by remember { mutableStateOf(prefs.getBoolean("swap", false)) }
    var natural by remember { mutableStateOf(prefs.getBoolean("natural", true)) }
    var vibration by remember { mutableStateOf(prefs.getBoolean("vibration", true)) }
    var speed by remember { mutableFloatStateOf(prefs.getFloat("speed", 1f)) }
    var settings by remember { mutableStateOf(false) }
    var keyboard by remember { mutableStateOf(false) }
    val held = remember { mutableStateListOf<String>() }
    val ime = WindowInsets.ime
    val density = LocalDensity.current
    LaunchedEffect(keyboard, ime, density) {
        if (keyboard) {
            snapshotFlow { ime.getBottom(density) }.first { it > 0 }
            snapshotFlow { ime.getBottom(density) }.first { it == 0 }
            keyboard = false
        }
    }

    DisposableEffect(view) {
        val activity = context as? Activity
        val orientation = activity?.requestedOrientation
        val awake = view.keepScreenOn
        activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        view.keepScreenOn = true
        onDispose {
            view.keepScreenOn = awake
            if (orientation != null) activity.requestedOrientation = orientation
        }
    }
    fun reset() {
        held.clear()
        send(event("release"))
    }
    fun logical(button: String) = when {
        swap && button == "left" -> "right"
        swap && button == "right" -> "left"
        else -> button
    }
    fun emit(message: JSONObject) {
        if (message.has("button")) {
            val name = logical(message.getString("button"))
            message.put("button", name)
            if (message.optBoolean("down") && name !in held) held.add(name)
            if (message.has("down") && !message.optBoolean("down")) held.remove(name)
            if (vibration && message.optBoolean("down", true)) view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
        }
        send(message)
    }
    LaunchedEffect(ready) {
        held.clear()
        if (!ready) { settings = false; keyboard = false }
        while (ready) {
            delay(800)
            held.firstOrNull()?.let { send(event("button").put("button", it).put("down", true)) }
        }
    }
    Surface(Modifier.fillMaxSize()) {
        Column(Modifier.safeDrawingPadding().imePadding().padding(horizontal = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = close) { Text(L.t("Done")) }
                Spacer(Modifier.weight(1f))
                if (ready) {
                    IconToggleButton(checked = keyboard, onCheckedChange = { keyboard = it }) {
                        Icon(Icons.Default.Keyboard, L.t("Keyboard"))
                    }
                    IconToggleButton(checked = buttons, onCheckedChange = {
                        reset(); buttons = it; prefs.edit().putBoolean("buttons", it).apply()
                    }) { Icon(Icons.Default.Mouse, L.t(if (buttons) "With buttons" else "Without buttons")) }
                    IconButton(onClick = { reset(); keyboard = false; settings = true }) { Icon(Icons.Default.Settings, L.t("Settings")) }
                }
            }
            if (!ready) {
                Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                    if (error == null) CircularProgressIndicator() else Text(L.t(error))
                    TextButton(onClick = retry) { Text(L.t("Retry")) }
                }
            } else if (!settings) {
                if (keyboard) AndroidView(factory = ::TrackpadKeyboard, modifier = Modifier.size(1.dp),
                    update = { it.send = send })

                if (buttons) Row {
                    for ((name, title) in listOf("left" to "Left mouse button", "middle" to "Middle mouse button", "right" to "Right mouse button")) {
                        val label = L.t(if (swap && name == "left") "Right mouse button" else if (swap && name == "right") "Left mouse button" else title)
                        val color = if (logical(name) in held) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainerHigh
                        Box(Modifier.weight(if (name == "middle") 0.8f else 1.1f).height(48.dp)
                            .padding(1.dp).background(color, MaterialTheme.shapes.small)
                            .semantics { role = Role.Button; onClick { emit(event("click").put("button", name).put("count", 1)); true } }
                            .pointerInput(name, swap) {
                                detectTapGestures(onPress = {
                                    emit(event("button").put("button", name).put("down", true))
                                    try { tryAwaitRelease() } finally { emit(event("button").put("button", name).put("down", false)) }
                                })
                            }, contentAlignment = Alignment.Center) { Text(label) }
                    }
                }
                AndroidView(factory = { TouchSurface(it) }, modifier = Modifier.weight(1f).fillMaxWidth().padding(vertical = 4.dp)
                    .background(MaterialTheme.colorScheme.surfaceContainer, MaterialTheme.shapes.large),
                    update = {
                        it.contentDescription = L.t("Trackpad")
                        it.gesture.speed = speed
                        it.gesture.natural = natural
                        it.gesture.spaces = spaces
                        it.gesture.zoomEnabled = zoom
                        it.gesture.windowSwitcher = windowSwitcher
                        it.gesture.emit = ::emit
                    })
            }
        }
    }
    if (settings) AlertDialog(onDismissRequest = { settings = false }, title = { Text(L.t("Trackpad")) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            Toggle(L.t("Swap mouse buttons"), swap) { swap = it; prefs.edit().putBoolean("swap", it).apply() }
            Toggle(L.t("Natural scrolling"), natural) { natural = it; prefs.edit().putBoolean("natural", it).apply() }
            Toggle(L.t("Click vibration"), vibration) { vibration = it; prefs.edit().putBoolean("vibration", it).apply() }
            Text(L.t("Cursor speed"))
            Slider(speed, { speed = it }, valueRange = 0.25f..3f, onValueChangeFinished = { prefs.edit().putFloat("speed", speed).apply() })
        }
    }, confirmButton = { TextButton(onClick = { settings = false }) { Text(L.t("Done")) } })

}

@Composable
private fun Toggle(label: String, value: Boolean, change: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Switch(value, change)
    }
}
