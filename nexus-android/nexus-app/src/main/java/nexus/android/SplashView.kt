package nexus.android

import android.provider.Settings
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.PI
import kotlin.math.min
import kotlin.math.sin

/**
 * The launch animation over the window: the background, the Nexus mark, a light pulse along its links, the name
 * with a progress bar, then a fade into the app. About a second in all; [LaunchSplash] says when it plays. With
 * animations turned off in the system, it shows the last frame for a moment and leaves.
 */
@Composable
fun SplashView(finished: () -> Unit) {
    val context = LocalContext.current
    val still = remember {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    var time by remember { mutableFloatStateOf(if (still) LaunchSplash.DURATION else 0f) }
    var leaving by remember { mutableStateOf(false) }
    val shown by animateFloatAsState(if (leaving) 0f else 1f, tween(LaunchSplash.FADE_MILLIS), label = "splash")

    LaunchedEffect(Unit) {
        if (still) {
            kotlinx.coroutines.delay(400)
        } else {
            val start = androidx.compose.runtime.withFrameNanos { it }
            while (time < LaunchSplash.DURATION) {
                androidx.compose.runtime.withFrameNanos { time = (it - start) / 1_000_000_000f }
            }
        }
        leaving = true
        kotlinx.coroutines.delay(LaunchSplash.FADE_MILLIS.toLong())
        finished()
    }

    val background = LaunchSplash.progress(time, 0f, LaunchSplash.LOGO_START)
    val logo = LaunchSplash.progress(time, LaunchSplash.LOGO_START, LaunchSplash.PULSE_START)
    val pulse = LaunchSplash.progress(time, LaunchSplash.PULSE_START, LaunchSplash.TEXT_START)
    val text = LaunchSplash.progress(time, LaunchSplash.TEXT_START, LaunchSplash.APP_START)
    val bar = LaunchSplash.progress(time, LaunchSplash.TEXT_START, LaunchSplash.DURATION)
    // The pulse flares and settles into a steady glow.
    val flare = if (pulse < 1f) sin(pulse * PI).toFloat() else 0f

    Box(
        Modifier
            .fillMaxSize()
            .alpha(shown)
            .background(SplashColors.base)
            .drawBehind { drawBackdrop(background) }
            .semantics { contentDescription = "Nexus" },
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Canvas(
                Modifier
                    .size(width = 112.dp, height = 120.dp)
                    .alpha(logo)
                    .scale(0.9f + 0.1f * logo + 0.03f * flare),
            ) {
                drawMark(links = 0.25f + 0.75f * pulse, glow = 0.55f + 0.45f * pulse + 0.6f * flare)
            }
            Text(
                "NEXUS",
                color = Color.White,
                fontSize = 24.sp,
                letterSpacing = 6.sp,
                modifier = Modifier
                    .padding(top = 22.dp)
                    .alpha(text)
                    .offset(y = (8 * (1 - text)).dp),
            )
            Box(
                Modifier
                    .padding(top = 20.dp)
                    .width(110.dp)
                    .height(4.dp)
                    .alpha(text)
                    .clip(RoundedCornerShape(2.dp))
                    .background(Color.White.copy(alpha = 0.14f)),
            ) {
                Box(
                    Modifier
                        .width((110 * bar).coerceAtLeast(4f).dp)
                        .height(4.dp)
                        .clip(RoundedCornerShape(2.dp))
                        .background(Brush.horizontalGradient(listOf(SplashColors.link, SplashColors.link.copy(alpha = 0.75f)))),
                )
            }
        }
    }
}

private object SplashColors {
    /** The colour of the system splash before it (`values-v31/themes.xml`), under everything else. */
    val base = Color(0xFF0A1242)
    val link = Color(0xFF4FF2E8)
    val bodyTop = Color.White
    val bodyBottom = Color(0xFFDBE3FF)
    val detail = Color(0xFF1A1F5C)
}

/** The deep blue of the concept with two soft violet waves, as on the Nexus icon. */
private fun DrawScope.drawBackdrop(reveal: Float) {
    if (reveal <= 0f) return
    val w = size.width
    val h = size.height
    drawRect(
        Brush.linearGradient(
            listOf(Color(0xFF0A1242), Color(0xFF121C73), Color(0xFF1F1A80)),
            start = Offset.Zero,
            end = Offset(w, h),
        ),
        alpha = reveal,
    )
    drawCircle(
        Brush.radialGradient(listOf(Color(0xFF5C4DF2).copy(alpha = 0.40f), Color.Transparent), center = Offset(w * 0.9f, h * 0.3f), radius = w * 0.9f),
        radius = w * 0.9f,
        center = Offset(w * 0.9f, h * 0.3f),
        alpha = reveal,
    )
    drawCircle(
        Brush.radialGradient(listOf(Color(0xFF3833D9).copy(alpha = 0.40f), Color.Transparent), center = Offset(w * 0.1f, h * 0.85f), radius = w * 0.9f),
        radius = w * 0.9f,
        center = Offset(w * 0.1f, h * 0.85f),
        alpha = reveal,
    )
    val glow = min(w, h) * 0.6f
    drawCircle(
        Brush.radialGradient(listOf(Color(0xFF4D5CFF).copy(alpha = 0.35f), Color.Transparent), center = center, radius = glow),
        radius = glow,
        alpha = reveal,
    )
}

/** The part of the icon's 1024-point grid that the mark fills (`assets/AppIcon.svg`). */
private val crop = Rect(120f, 80f, 930f, 940f)

private val linkLines = listOf(
    Offset(421f, 467f) to Offset(358f, 575f), Offset(369f, 437f) to Offset(307f, 545f),
    Offset(603f, 467f) to Offset(666f, 575f), Offset(655f, 437f) to Offset(717f, 545f),
    Offset(354f, 712f) to Offset(630f, 712f), Offset(354f, 772f) to Offset(630f, 772f),
)

/** The Nexus mark: a laptop above a phone and a tablet, joined by glowing links. */
private fun DrawScope.drawMark(links: Float, glow: Float) {
    val scale = min(size.width / crop.width, size.height / crop.height)
    val dx = (size.width - crop.width * scale) / 2f
    val dy = (size.height - crop.height * scale) / 2f
    withTransform({
        translate(dx, dy)
        scale(scale, scale, pivot = Offset.Zero)
        translate(-crop.left, -crop.top)
    }) {
        // The glow: wider, fainter strokes under each link.
        for ((width, alpha) in listOf(22f + 46f * glow to 0.10f, 22f + 22f * glow to 0.22f)) {
            for ((from, to) in linkLines) {
                drawLine(SplashColors.link.copy(alpha = alpha * links), from, to, strokeWidth = width, cap = StrokeCap.Round)
            }
        }
        for ((from, to) in linkLines) {
            drawLine(SplashColors.link.copy(alpha = links), from, to, strokeWidth = 22f, cap = StrokeCap.Round)
        }
        val body = devices()
        translate(0f, 14f) { drawPath(body, Color(0xFF050829).copy(alpha = 0.35f)) }
        drawPath(body, Brush.verticalGradient(listOf(SplashColors.bodyTop, SplashColors.bodyBottom), startY = 96f, endY = 920f))
        drawPath(details(), SplashColors.detail)
    }
}

private fun devices(): Path = Path().apply {
    addRoundRect(RoundRect(Rect(Offset(332f, 96f), Size(360f, 252f)), CornerRadius(30f)))
    moveTo(292f, 360f)
    lineTo(732f, 360f)
    quadraticTo(732f, 410f, 686f, 410f)
    lineTo(338f, 410f)
    quadraticTo(292f, 410f, 292f, 360f)
    close()
    addRoundRect(RoundRect(Rect(Offset(138f, 600f), Size(174f, 284f)), CornerRadius(40f)))
    addRoundRect(RoundRect(Rect(Offset(672f, 600f), Size(244f, 320f)), CornerRadius(40f)))
}

private fun details(): Path = Path().apply {
    addRoundRect(RoundRect(Rect(Offset(472f, 368f), Size(80f, 13f)), CornerRadius(6.5f)))
    addRoundRect(RoundRect(Rect(Offset(201f, 616f), Size(48f, 10f)), CornerRadius(5f)))
    addOval(Rect(Offset(212f, 843f), Size(26f, 26f)))
    addRoundRect(RoundRect(Rect(Offset(770f, 616f), Size(48f, 10f)), CornerRadius(5f)))
    addOval(Rect(Offset(780f, 876f), Size(28f, 28f)))
}
