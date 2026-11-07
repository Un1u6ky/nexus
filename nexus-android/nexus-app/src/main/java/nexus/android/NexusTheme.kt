package nexus.android

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private val NexusLight = lightColorScheme(
    primary = Color(0xFF1B6B4A),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFD4EDE1),
    onPrimaryContainer = Color(0xFF0D3B28),
    secondary = Color(0xFF4A6356),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFCCE8D8),
    onSecondaryContainer = Color(0xFF1C3428),
    background = Color(0xFFF4F8F6),
    onBackground = Color(0xFF161D1A),
    surface = Color(0xFFF7FBF8),
    onSurface = Color(0xFF161D1A),
    surfaceContainer = Color(0xFFE7F0EB),
    surfaceContainerHigh = Color(0xFFDCE8E1),
    outline = Color(0xFF6F7A74),
)

private val NexusDark = darkColorScheme(
    primary = Color(0xFF8FD5B0),
    onPrimary = Color(0xFF00391F),
    primaryContainer = Color(0xFF0F5235),
    onPrimaryContainer = Color(0xFFABF2CB),
    secondary = Color(0xFFB2CCBE),
    onSecondary = Color(0xFF1D352A),
    secondaryContainer = Color(0xFF344C40),
    onSecondaryContainer = Color(0xFFCEE9DA),
    background = Color(0xFF0F1512),
    onBackground = Color(0xFFDEE4DF),
    surface = Color(0xFF0F1512),
    onSurface = Color(0xFFDEE4DF),
    surfaceContainer = Color(0xFF1B211E),
    surfaceContainerHigh = Color(0xFF252B28),
    outline = Color(0xFF89938D),
)

private val NexusShapes = Shapes(
    extraSmall = RoundedCornerShape(10.dp),
    small = RoundedCornerShape(14.dp),
    medium = RoundedCornerShape(18.dp),
    large = RoundedCornerShape(24.dp),
    extraLarge = RoundedCornerShape(32.dp),
)

private val NexusType = Typography(
    titleLarge = TextStyle(fontSize = 22.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp),
    titleMedium = TextStyle(fontSize = 18.sp, fontWeight = FontWeight.SemiBold),
    bodyLarge = TextStyle(fontSize = 16.sp, fontWeight = FontWeight.Normal),
    bodyMedium = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Normal),
    labelLarge = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Medium),
)

/** Follows the system dark mode. On Android 12 and newer the colours come from the wallpaper. */
@Composable
fun NexusTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val colors = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
            val context = LocalContext.current
            if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        }
        dark -> NexusDark
        else -> NexusLight
    }
    MaterialTheme(
        colorScheme = colors,
        shapes = NexusShapes,
        typography = NexusType,
        motionScheme = MotionScheme.expressive(),
        content = content,
    )
}
