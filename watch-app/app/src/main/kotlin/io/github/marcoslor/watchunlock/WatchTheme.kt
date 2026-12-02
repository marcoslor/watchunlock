package io.github.marcoslor.watchunlock

import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.wear.compose.material3.ColorScheme
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.dynamicColorScheme

/**
 * Wear OS Material 3 Expressive theme (docs/DESIGN.md §2).
 *
 * - Colour: the watch face's dynamic scheme where Wear OS offers one (API 35+
 *   with dynamic theming on), else [FallbackColors]. Green marks Ready only.
 * - Type, shapes and motion: the Material 3 defaults, which follow the system
 *   font size.
 * - Haptics: the platform's own (toggles, bezel ticks) stay as Wear OS has
 *   them. Only the unlock haptic is ours (WATCH-5, UnlockHaptic).
 */
object WatchTheme {
    /** Status icon tint for Ready (DESIGN.md §2). Never the only signal: the line says it. */
    val ReadyGreen = Color(0xFF6DD58C)

    /** A calm green-teal scheme on Wear's dark neutrals, for watches without dynamic colour. */
    val FallbackColors = ColorScheme(
        primary = Color(0xFF9CD6AE),
        primaryDim = Color(0xFF82BA94),
        primaryContainer = Color(0xFF1F5135),
        onPrimary = Color(0xFF00391F),
        onPrimaryContainer = Color(0xFFB8F2C8),
        secondary = Color(0xFFB4CCBA),
        secondaryDim = Color(0xFF99B09F),
        secondaryContainer = Color(0xFF354B3D),
        onSecondary = Color(0xFF203528),
        onSecondaryContainer = Color(0xFFD0E8D5),
        tertiary = Color(0xFFA2CDDB),
        tertiaryDim = Color(0xFF87B1BF),
        tertiaryContainer = Color(0xFF214C58),
        onTertiary = Color(0xFF033541),
        onTertiaryContainer = Color(0xFFBEE9F8),
        // Neutrals with a hint of the primary's green, so rows don't read purple.
        surfaceContainerLow = Color(0xFF161D19),
        surfaceContainer = Color(0xFF1E2621),
        surfaceContainerHigh = Color(0xFF29312C),
        onSurfaceVariant = Color(0xFFC0C9C1),
        outline = Color(0xFF8A938B),
        outlineVariant = Color(0xFF404943),
    )
}

@Composable
fun WatchTheme(content: @Composable () -> Unit) {
    val context = LocalContext.current
    MaterialTheme(
        colorScheme = dynamicColorScheme(context) ?: WatchTheme.FallbackColors,
        content = content,
    )
}
