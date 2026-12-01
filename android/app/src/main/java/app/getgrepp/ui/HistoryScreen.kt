package app.getgrepp.ui

import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.getgrepp.core.Session

/** Every session, newest first, by month. Tap a day to open it in the Log. */
@Composable
fun HistoryScreen(state: UiState, open: (Session) -> Unit) {
    val c = Grepp.colors
    val sessions = state.sessions.sortedByDescending { it.date }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp)) {
        item {
            Eyebrow("History")
            Text("${sessions.size} sessions", style = MaterialTheme.typography.displaySmall)
            StatusLine(state)
            Spacer(Modifier.height(12.dp))
        }
        if (sessions.isEmpty()) {
            item { Text("Nothing logged yet. Days you log show up here.", color = c.dim) }
        }
        var month: String? = null
        for (s in sessions) {
            val m = monthTitle(s.date)
            if (m != month) {
                month = m
                item(key = "m$m") {
                    Spacer(Modifier.height(12.dp))
                    Eyebrow(m, color = c.dim)
                    Spacer(Modifier.height(8.dp))
                }
            }
            item(key = s.dateString) {
                Card(Modifier.fillMaxWidth(), onClick = { open(s) }) {
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text(shortDay(s.date), style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                        Text("${s.exercises.sumOf { it.sets.size }} sets", color = c.dim, style = MaterialTheme.typography.labelMedium)
                    }
                    Spacer(Modifier.height(6.dp))
                    s.exercises.forEach { e ->
                        Text(e.line(s.dateString).substringAfter(' '), style = LogLineStyle, maxLines = 2)
                    }
                }
                Spacer(Modifier.height(10.dp))
            }
        }
    }
}
