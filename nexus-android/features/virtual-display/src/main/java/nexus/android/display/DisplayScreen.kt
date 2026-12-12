package nexus.android.display

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.os.Build
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Monitor
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import kotlinx.coroutines.delay
import nexus.android.core.L
import nexus.android.ui.Card
import nexus.android.ui.IconBadge

/** The Second display card of the Media tab: the computers that offer a monitor, each with Use as Display. */
@Composable
fun DisplayCard(display: PhoneDisplay, device: java.util.UUID? = null) {
    val peers = display.peers.filter { device == null || it.id == device }
    val context = LocalContext.current
    DisposableEffect(display) {
        display.startLooking()
        onDispose { display.stopLooking() }
    }
    Card {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            IconBadge(Icons.Filled.Monitor, active = display.showing != null, size = 48)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(L.t("Second display"), style = MaterialTheme.typography.titleMedium)
                if (peers.isEmpty()) {
                    Text(
                        L.t("Press Add Display in Nexus on a Mac, Windows, or Linux computer, and it shows up here."),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            }
        }
        peers.forEach { peer ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(peer.name, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
                Button(onClick = {
                    val (width, height) = screenPixels(context)
                    display.use(peer, width, height)
                }) { Text(L.t("Use as Display")) }
            }
        }
        if (display.showing == null && display.status.isNotEmpty()) {
            Text(L.t(display.status), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        }
        Text(
            L.t("Three fingers show Disconnect."),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodySmall,
        )
    }
}

/**
 * The physical screen in pixels, bars included, but for the strip beside the camera cut-out: the monitor reaches
 * the cut-out and stops there. Returned landscape, the long side first.
 */
private fun screenPixels(context: Context): Pair<Int, Int> {
    val activity = context.findActivity()
    val (width, height) = if (activity != null && Build.VERSION.SDK_INT >= 30) {
        val bounds = activity.windowManager.maximumWindowMetrics.bounds
        bounds.width() to bounds.height()
    } else {
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        activity?.windowManager?.defaultDisplay?.getRealMetrics(metrics) ?: return 1920 to 1080
        metrics.widthPixels to metrics.heightPixels
    }
    val cutout = if (Build.VERSION.SDK_INT >= 28) activity?.window?.decorView?.rootWindowInsets?.displayCutout else null
    val cut = if (cutout == null) 0 else maxOf(cutout.safeInsetTop, cutout.safeInsetLeft, cutout.safeInsetRight, cutout.safeInsetBottom)
    // As far from the other edge too, where the corners are as round.
    return maxOf(width, height) - 2 * cut to minOf(width, height)
}

private fun Context.findActivity(): Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is Activity) return current
        current = current.baseContext
    }
    return null
}

/** The computer's monitor over the whole screen, in landscape, with the system bars hidden. */
@Composable
fun DisplayFullScreen(display: PhoneDisplay) {
    val peer = display.showing ?: return
    val viewer = display.viewer ?: return
    val context = LocalContext.current
    val view = LocalView.current
    var barShown by remember { mutableStateOf(true) }
    BackHandler { display.disconnect() }
    DisposableEffect(Unit) {
        val activity = context.findActivity()
        val before = activity?.requestedOrientation ?: ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        val window = activity?.window
        val insets = window?.let { WindowCompat.getInsetsController(it, view) }
        insets?.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        insets?.hide(WindowInsetsCompat.Type.systemBars())
        // The window reaches the edges; the picture itself stops at the cut-out (padding below).
        val cutout = if (Build.VERSION.SDK_INT >= 28) window?.attributes?.layoutInDisplayCutoutMode else null
        if (Build.VERSION.SDK_INT >= 28 && window != null) {
            window.attributes = window.attributes.apply { layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES }
        }
        view.keepScreenOn = true
        onDispose {
            view.keepScreenOn = false
            if (Build.VERSION.SDK_INT >= 28 && window != null && cutout != null) {
                window.attributes = window.attributes.apply { layoutInDisplayCutoutMode = cutout }
            }
            insets?.show(WindowInsetsCompat.Type.systemBars())
            activity?.requestedOrientation = before
        }
    }
    LaunchedEffect(display.connected) {
        // The bar shows for a moment when the picture starts, then gives the whole screen to the computer.
        if (display.connected) {
            barShown = true
            delay(3000)
            barShown = false
        }
    }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        // The monitor was made without the strip beside the camera cut-out and one as wide at the other end,
        // under the round corners. Android reports the cut-out on its own side only.
        val cutout = WindowInsets.displayCutout
        val density = LocalDensity.current
        val direction = LocalLayoutDirection.current
        val side = with(density) { maxOf(cutout.getLeft(this, direction), cutout.getRight(this, direction)).toDp() }
        Box(Modifier.fillMaxSize().padding(horizontal = side)) {
            AndroidView(
                factory = { context -> DisplaySurface(context, viewer) { barShown = !barShown } },
                update = { it.attach(viewer) },
                modifier = Modifier.fillMaxSize(),
            )
            PointerOverlay(viewer)
            // Until the first picture the surface holds whatever the decoder left in it, green on some phones.
            if (!display.pictureShown) Box(Modifier.fillMaxSize().background(Color.Black))
        }
        if (!display.connected) {
            Column(
                Modifier.align(Alignment.Center).padding(32.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                CircularProgressIndicator(color = Color.White)
                Text(L.f(display.status, display.statusName), color = Color.White)
                OutlinedButton(onClick = display::disconnect) { Text(L.t("Cancel"), color = Color.White) }
            }
        }
        AnimatedVisibility(
            visible = display.connected && barShown,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.align(Alignment.TopCenter).padding(top = 12.dp),
        ) {
            Surface(shape = RoundedCornerShape(28.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.92f)) {
                Row(
                    Modifier.padding(horizontal = 18.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(peer.name, style = MaterialTheme.typography.titleSmall)
                    Text(L.f("%lld fps", display.framesPerSecond), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(L.t("Three fingers hide this bar."), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                    Button(
                        onClick = display::disconnect,
                        colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error, contentColor = MaterialTheme.colorScheme.onError),
                    ) { Text(L.t("Disconnect")) }
                }
            }
        }
    }
}

/** Draws the pointer Windows and Linux send apart from the picture; a Mac draws it into the picture itself. */
@Composable
private fun PointerOverlay(viewer: DisplayViewer) {
    var frame by remember { mutableStateOf<CursorFrame?>(null) }
    var image by remember { mutableStateOf<ImageBitmap?>(null) }
    var generation by remember { mutableStateOf(-1) }
    LaunchedEffect(viewer) {
        while (true) {
            withFrameNanos { }
            val next = viewer.cursor()
            if (next != null && next.generation != generation) {
                image = Bitmap.createBitmap(next.colors, next.width, next.height, Bitmap.Config.ARGB_8888).asImageBitmap()
                generation = next.generation
            }
            frame = next
        }
    }
    Canvas(Modifier.fillMaxSize()) {
        val shown = frame ?: return@Canvas
        val bitmap = image ?: return@Canvas
        if (viewer.frameWidth <= 0 || viewer.frameHeight <= 0) return@Canvas
        val scaleX = size.width / viewer.frameWidth
        val scaleY = size.height / viewer.frameHeight
        drawImage(
            bitmap,
            dstOffset = IntOffset(((shown.x - shown.hotX) * scaleX).toInt(), ((shown.y - shown.hotY) * scaleY).toInt()),
            dstSize = IntSize((shown.width * scaleX).toInt().coerceAtLeast(1), (shown.height * scaleY).toInt().coerceAtLeast(1)),
        )
    }
}

/** The surface MediaCodec draws into, and the touches that become the computer's mouse. */
private class DisplaySurface(context: Context, viewer: DisplayViewer, private val onMenu: () -> Unit) : SurfaceView(context), SurfaceHolder.Callback {
    private var viewer: DisplayViewer = viewer
    private val mouse = TouchMouse(
        slop = ViewConfiguration.get(context).scaledTouchSlop.toFloat(),
        // A scroll follows the finger in device pixels, about the computer's pixels on this monitor.
        scale = 1f,
    )
    private val holdCheck = object : Runnable {
        override fun run() {
            perform(mouse.tick(SystemClock.uptimeMillis()))
            if (mouse.pending) postDelayed(this, 50)
        }
    }

    init {
        holder.addCallback(this)
    }

    fun attach(next: DisplayViewer) {
        if (next === viewer) return
        viewer.surface = null
        viewer = next
        if (holder.surface?.isValid == true) next.surface = holder.surface
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        viewer.surface = holder.surface
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        viewer.surface = holder.surface
        viewer.refresh()
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        viewer.surface = null
    }

    @Suppress("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val lifting = event.actionMasked == MotionEvent.ACTION_POINTER_UP
        var count = 0
        var sumX = 0f
        var sumY = 0f
        for (index in 0 until event.pointerCount) {
            if (lifting && index == event.actionIndex) continue
            count++
            sumX += event.getX(index)
            sumY += event.getY(index)
        }
        val x = if (count > 0) sumX / count else event.x
        val y = if (count > 0) sumY / count else event.y
        when (event.actionMasked) {
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> perform(mouse.ended(x, y))
            else -> perform(mouse.touches(count, x, y, SystemClock.uptimeMillis()))
        }
        removeCallbacks(holdCheck)
        if (mouse.pending) postDelayed(holdCheck, 50)
        return true
    }

    private fun perform(actions: List<TouchAction>) {
        val w = width.toFloat()
        val h = height.toFloat()
        for (action in actions) {
            when (action) {
                is TouchAction.Move -> viewer.move(action.x, action.y, w, h)
                is TouchAction.Button -> viewer.button(action.button, action.down, action.x, action.y, w, h)
                is TouchAction.Scroll -> viewer.scroll(action.delta)
                TouchAction.Menu -> onMenu()
            }
        }
    }
}
