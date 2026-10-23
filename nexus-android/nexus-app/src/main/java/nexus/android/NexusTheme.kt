package nexus.android

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private val NexusColors = lightColorScheme(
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

@Composable
fun NexusTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = NexusColors,
        shapes = NexusShapes,
        typography = NexusType,
        motionScheme = MotionScheme.expressive(),
        content = content,
    )
}
