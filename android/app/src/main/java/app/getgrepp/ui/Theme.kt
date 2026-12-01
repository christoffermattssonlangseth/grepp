package app.getgrepp.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import app.getgrepp.R

/** Grepp's palette: LiftLog/Theme.swift, Shared/Brand.swift and site/style.css. */
@Immutable
data class GreppColors(
    val accent: Color,
    val ground: Color,
    val surface: Color,
    val raised: Color,
    val rule: Color,
    val ink: Color,
    val dim: Color,
    val progress: Color,
    val stall: Color,
    val accentInk: Color,
)

val LightGrepp = GreppColors(
    accent = Color(0xFFC6613F), ground = Color(0xFFFAF9F5), surface = Color(0xFFFFFFFF), raised = Color(0xFFF0EEE6),
    rule = Color(0xFFE3E1DA), ink = Color(0xFF262624), dim = Color(0xFF73726C), progress = Color(0xFF29804D),
    stall = Color(0xFFCC8C1A), accentInk = Color(0xFFA8502F),
)

val DarkGrepp = GreppColors(
    accent = Color(0xFFC6613F), ground = Color(0xFF262624), surface = Color(0xFF30302E), raised = Color(0xFF3B3B38),
    rule = Color(0xFF444340), ink = Color(0xFFFAF9F5), dim = Color(0xFFA6A39A), progress = Color(0xFF5CB87A),
    stall = Color(0xFFCC8C1A), accentInk = Color(0xFFE98A66),
)

val LocalGrepp = staticCompositionLocalOf { LightGrepp }

@OptIn(androidx.compose.ui.text.ExperimentalTextApi::class)
private fun variable(res: Int, weight: Int) =
    Font(res, FontWeight(weight), variationSettings = FontVariation.Settings(FontVariation.weight(weight)))

/** Newsreader for headings, DM Sans for text, Roboto Mono for log lines (all OFL, see assets/licenses). */
val Serif = FontFamily(variable(R.font.newsreader, 400), variable(R.font.newsreader, 500), variable(R.font.newsreader, 600))
val Sans = FontFamily(variable(R.font.dm_sans, 400), variable(R.font.dm_sans, 500), variable(R.font.dm_sans, 600), variable(R.font.dm_sans, 700))
val Mono = FontFamily(variable(R.font.roboto_mono, 400), variable(R.font.roboto_mono, 500))

object Grepp {
    val colors: GreppColors @Composable get() = LocalGrepp.current
}

@Composable
fun GreppTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val c = if (dark) DarkGrepp else LightGrepp
    val scheme = if (dark) {
        darkColorScheme(
            primary = c.accent, onPrimary = Color.White, background = c.ground, onBackground = c.ink,
            surface = c.ground, onSurface = c.ink, surfaceVariant = c.raised, onSurfaceVariant = c.dim,
            surfaceContainer = c.surface, surfaceContainerHigh = c.raised, surfaceContainerHighest = c.raised,
            surfaceContainerLow = c.surface, surfaceContainerLowest = c.ground,
            outline = c.rule, outlineVariant = c.rule, secondaryContainer = c.raised, onSecondaryContainer = c.ink,
            primaryContainer = c.raised, onPrimaryContainer = c.accentInk, error = Color(0xFFF0B04A),
        )
    } else {
        lightColorScheme(
            primary = c.accent, onPrimary = Color.White, background = c.ground, onBackground = c.ink,
            surface = c.ground, onSurface = c.ink, surfaceVariant = c.raised, onSurfaceVariant = c.dim,
            surfaceContainer = c.surface, surfaceContainerHigh = c.raised, surfaceContainerHighest = c.raised,
            surfaceContainerLow = c.surface, surfaceContainerLowest = c.surface,
            outline = c.rule, outlineVariant = c.rule, secondaryContainer = c.raised, onSecondaryContainer = c.ink,
            primaryContainer = c.raised, onPrimaryContainer = c.accentInk, error = Color(0xFF8F5400),
        )
    }
    val base = Typography()
    val type = Typography(
        displaySmall = TextStyle(fontFamily = Serif, fontWeight = FontWeight(500), fontSize = 34.sp, lineHeight = 38.sp),
        headlineMedium = TextStyle(fontFamily = Serif, fontWeight = FontWeight(500), fontSize = 28.sp, lineHeight = 32.sp),
        headlineSmall = TextStyle(fontFamily = Serif, fontWeight = FontWeight(500), fontSize = 22.sp, lineHeight = 26.sp),
        titleLarge = TextStyle(fontFamily = Serif, fontWeight = FontWeight(500), fontSize = 20.sp, lineHeight = 24.sp),
        titleMedium = base.titleMedium.copy(fontFamily = Sans, fontWeight = FontWeight(600)),
        titleSmall = base.titleSmall.copy(fontFamily = Sans, fontWeight = FontWeight(600)),
        bodyLarge = base.bodyLarge.copy(fontFamily = Sans),
        bodyMedium = base.bodyMedium.copy(fontFamily = Sans),
        bodySmall = base.bodySmall.copy(fontFamily = Sans),
        labelLarge = base.labelLarge.copy(fontFamily = Sans, fontWeight = FontWeight(600)),
        labelMedium = base.labelMedium.copy(fontFamily = Sans, fontWeight = FontWeight(600)),
        labelSmall = base.labelSmall.copy(fontFamily = Sans, fontWeight = FontWeight(600), letterSpacing = 0.8.sp),
    )
    CompositionLocalProvider(LocalGrepp provides c) {
        MaterialTheme(colorScheme = scheme, typography = type, content = content)
    }
}

/** A log line, as the file has it. */
val LogLineStyle: TextStyle @Composable get() = TextStyle(fontFamily = Mono, fontSize = 13.sp, lineHeight = 18.sp, color = Grepp.colors.ink)
