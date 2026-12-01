package app.getgrepp.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.getgrepp.core.Analytics
import app.getgrepp.core.TrendPoint
import app.getgrepp.core.WorkSet

/** Estimated 1RM per lift over time (reps for bodyweight lifts). */
@Composable
fun TrendsScreen(state: UiState) {
    val c = Grepp.colors
    val lifts = remember(state.sessions) { Analytics.lifts(state.sessions) }
    var chosen by rememberSaveable { mutableStateOf<String?>(null) }
    val lift = lifts.firstOrNull { it.canonical == chosen } ?: lifts.firstOrNull()
    val metrics = lift?.let { Analytics.availableMetrics(it.canonical, state.sessions) } ?: emptyList()
    var metricName by rememberSaveable(lift?.canonical) { mutableStateOf<String?>(null) }
    val metric = metrics.firstOrNull { it.name == metricName } ?: metrics.firstOrNull()
    val points = if (lift != null && metric != null) Analytics.series(lift.canonical, metric, state.sessions) else emptyList()

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp)) {
        item {
            Eyebrow("Trends")
            Text(lift?.let { prettyName(it.name) } ?: "Trends", style = MaterialTheme.typography.displaySmall)
            Spacer(Modifier.height(12.dp))
        }
        if (lifts.isEmpty()) {
            item { Text("Log a few sessions and each lift's trend shows up here.", color = c.dim) }
            return@LazyColumn
        }
        item {
            LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(lifts) { l ->
                    FilterChip(
                        selected = l.canonical == lift?.canonical, onClick = { chosen = l.canonical },
                        label = { Text(prettyName(l.name)) },
                        colors = FilterChipDefaults.filterChipColors(selectedContainerColor = c.accent.copy(alpha = 0.16f), selectedLabelColor = c.accentInk),
                    )
                }
            }
            Spacer(Modifier.height(16.dp))
        }
        item {
            Card(Modifier.fillMaxWidth()) {
                if (metrics.size > 1) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        metrics.forEach { m ->
                            FilterChip(selected = m == metric, onClick = { metricName = m.name }, label = { Text(m.label) })
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                }
                val latest = points.lastOrNull()
                Eyebrow(metric?.label ?: "", color = c.dim)
                Row(verticalAlignment = Alignment.Bottom) {
                    Text(
                        latest?.let { WorkSet.formatWeight(Math.round(it.value * 2) / 2.0) } ?: "–",
                        style = TextStyle(fontFamily = Serif, fontWeight = FontWeight(500), fontSize = 44.sp),
                    )
                    Text(" ${metric?.unit ?: ""}", color = c.dim, modifier = Modifier.padding(bottom = 8.dp))
                    Spacer(Modifier.weight(1f))
                    Analytics.change(points)?.let { d ->
                        val color = if (d > 0) c.progress else c.stall
                        val sign = if (d > 0) "+" else if (d < 0) "−" else "±"
                        Text("$sign${WorkSet.formatWeight(Math.round(Math.abs(d) * 2) / 2.0)} ${metric?.unit}", color = color,
                            style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(bottom = 8.dp))
                    }
                }
                Spacer(Modifier.height(12.dp))
                TrendChart(points, Modifier.fillMaxWidth().height(200.dp))
                if (points.size >= 2) {
                    Row {
                        Text(shortDay(points.first().date), color = c.dim, style = MaterialTheme.typography.labelSmall, modifier = Modifier.weight(1f))
                        Text(shortDay(points.last().date), color = c.dim, style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Eyebrow("Sessions", color = c.dim)
            Spacer(Modifier.height(6.dp))
        }
        items(points.reversed()) { p ->
            Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(shortDay(p.date), modifier = Modifier.weight(0.32f), style = MaterialTheme.typography.bodyMedium)
                Text(p.tokens, style = LogLineStyle, modifier = Modifier.weight(0.5f), maxLines = 1)
                Text(
                    WorkSet.formatWeight(Math.round(p.value * 2) / 2.0) + if (p.isRecord) " ★" else "",
                    color = if (p.isRecord) c.accentInk else c.ink, style = MaterialTheme.typography.labelLarge,
                )
            }
        }
    }
}

@Composable
fun TrendChart(points: List<TrendPoint>, modifier: Modifier = Modifier) {
    val c = Grepp.colors
    Canvas(modifier) {
        val pad = 8.dp.toPx()
        val w = size.width - 2 * pad
        val h = size.height - 2 * pad
        // Guide lines.
        for (i in 0..3) {
            val y = pad + h * i / 3f
            drawLine(c.rule, Offset(pad, y), Offset(pad + w, y), strokeWidth = 1.dp.toPx())
        }
        if (points.isEmpty()) return@Canvas
        val min = points.minOf { it.value }
        val max = points.maxOf { it.value }
        val span = (max - min).takeIf { it > 0 } ?: 1.0
        val lo = min - span * 0.1
        val hi = max + span * 0.1
        val t0 = points.first().date.toEpochDay()
        val t1 = points.last().date.toEpochDay()
        fun at(p: TrendPoint): Offset {
            val x = if (t1 == t0) pad + w / 2 else pad + w * ((p.date.toEpochDay() - t0).toFloat() / (t1 - t0))
            val y = pad + h * (1 - ((p.value - lo) / (hi - lo)).toFloat())
            return Offset(x, y)
        }
        val path = Path()
        points.forEachIndexed { i, p -> at(p).let { if (i == 0) path.moveTo(it.x, it.y) else path.lineTo(it.x, it.y) } }
        drawPath(path, c.accent, style = Stroke(width = 2.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
        points.forEach { p ->
            val o = at(p)
            if (p.isRecord) {
                drawCircle(c.accent, radius = 5.dp.toPx(), center = o)
                drawCircle(c.surface, radius = 2.dp.toPx(), center = o)
            } else {
                drawCircle(c.accent, radius = 3.dp.toPx(), center = o)
            }
        }
    }
}
