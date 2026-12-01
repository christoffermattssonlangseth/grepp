package app.getgrepp.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.getgrepp.core.WorkSet
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale

/** A small capitalised label above a heading, as on the site and in the iOS app. */
@Composable
fun Eyebrow(text: String, color: Color = Grepp.colors.accentInk, modifier: Modifier = Modifier) {
    Text(
        text.uppercase(Locale.getDefault()),
        modifier = modifier,
        style = TextStyle(fontFamily = Sans, fontWeight = FontWeight(650), fontSize = 11.sp, letterSpacing = 1.2.sp),
        color = color,
    )
}

/** A soft card: surface on the ground, a hairline rule. */
@Composable
fun Card(modifier: Modifier = Modifier, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    val c = Grepp.colors
    if (onClick != null) {
        Surface(onClick = onClick, modifier = modifier, shape = shape, color = c.surface, border = BorderStroke(1.dp, c.rule)) {
            Column(Modifier.padding(16.dp), content = content)
        }
    } else {
        Surface(modifier = modifier, shape = shape, color = c.surface, border = BorderStroke(1.dp, c.rule)) {
            Column(Modifier.padding(16.dp), content = content)
        }
    }
}

/** One set as a pill: "100 × 5", "BW × 8", "BW+5 × 6". */
@Composable
fun SetPill(set: WorkSet, highlight: Boolean = false) {
    val c = Grepp.colors
    val load = when {
        set.weight != null -> WorkSet.formatWeight(set.weight)
        set.added != null && set.added > 0 -> "BW+${WorkSet.formatWeight(set.added)}"
        else -> "BW"
    }
    Box(
        Modifier
            .background(if (highlight) c.accent.copy(alpha = 0.14f) else c.raised, RoundedCornerShape(8.dp))
            .padding(horizontal = 8.dp, vertical = 4.dp),
    ) {
        Text("$load × ${set.reps}", style = TextStyle(fontFamily = Sans, fontWeight = FontWeight(600), fontSize = 13.sp), color = c.ink)
    }
}

/** "bench-press" → "Bench press". */
fun prettyName(name: String): String =
    name.replace('-', ' ').replace('_', ' ').replaceFirstChar { it.titlecase(Locale.getDefault()) }

private val dayFormat = DateTimeFormatter.ofPattern("EEEE d MMMM", Locale.getDefault())
private val shortDayFormat = DateTimeFormatter.ofPattern("EEE d MMM", Locale.getDefault())
private val monthFormat = DateTimeFormatter.ofPattern("MMMM yyyy", Locale.getDefault())

fun dayTitle(d: LocalDate, today: LocalDate = LocalDate.now()): String = when (d) {
    today -> "Today"
    today.minusDays(1) -> "Yesterday"
    today.plusDays(1) -> "Tomorrow"
    else -> dayFormat.format(d)
}

fun shortDay(d: LocalDate): String = shortDayFormat.format(d)
fun monthTitle(d: LocalDate): String = monthFormat.format(d)
