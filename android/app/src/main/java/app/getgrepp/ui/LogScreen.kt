package app.getgrepp.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.KeyboardArrowLeft
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material3.Button
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SuggestionChip
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import app.getgrepp.core.Analytics
import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.LineRef
import app.getgrepp.core.LiftNames
import app.getgrepp.core.Session
import app.getgrepp.core.WorkSet
import app.getgrepp.core.WorkoutParser
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LogScreen(model: AppModel, state: UiState) {
    val c = Grepp.colors
    val session = state.sessions.firstOrNull { it.date == state.date }
    var editing by remember { mutableStateOf<Pair<ExerciseEntry?, Session?>?>(null) }
    var picking by remember { mutableStateOf(false) }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(20.dp)) {
        item {
            Eyebrow("Log")
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(dayTitle(state.date), style = androidx.compose.material3.MaterialTheme.typography.displaySmall, modifier = Modifier.weight(1f))
                IconButton(onClick = { model.setDate(state.date.minusDays(1)) }) { Icon(Icons.Filled.KeyboardArrowLeft, "Previous day", tint = c.dim) }
                IconButton(onClick = { picking = true }) { Icon(Icons.Filled.DateRange, "Pick a date", tint = c.accent) }
                IconButton(onClick = { model.setDate(state.date.plusDays(1)) }) { Icon(Icons.Filled.KeyboardArrowRight, "Next day", tint = c.dim) }
            }
            val sets = session?.exercises?.sumOf { it.sets.size } ?: 0
            Text(
                if (session == null) "Nothing logged on ${shortDay(state.date)}." else "${session.exercises.size} lifts · $sets sets · ${shortDay(state.date)}",
                color = c.dim, style = androidx.compose.material3.MaterialTheme.typography.bodyMedium,
            )
            StatusLine(state)
            Spacer(Modifier.height(16.dp))
        }
        if (session != null) {
            items(session.exercises, key = { it.id }) { entry ->
                EntryCard(entry, session, state.sessions) { editing = entry to session }
                Spacer(Modifier.height(12.dp))
            }
        }
        item {
            Button(onClick = { editing = null to session }, modifier = Modifier.fillMaxWidth().height(52.dp), enabled = !state.needsSetup) {
                Icon(Icons.Filled.Add, null)
                Spacer(Modifier.width(8.dp))
                Text("Add exercise")
            }
        }
    }

    if (picking) {
        val pickerState = rememberDatePickerState(initialSelectedDateMillis = state.date.atStartOfDay().toInstant(ZoneOffset.UTC).toEpochMilli())
        DatePickerDialog(
            onDismissRequest = { picking = false },
            confirmButton = {
                TextButton(onClick = {
                    pickerState.selectedDateMillis?.let { model.setDate(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate()) }
                    picking = false
                }) { Text("Go") }
            },
            dismissButton = { TextButton(onClick = { picking = false }) { Text("Cancel") } },
        ) { DatePicker(pickerState) }
    }

    editing?.let { (entry, sess) ->
        EntryEditor(model, state, entry, sess, onClose = { editing = null })
    }
}

@Composable
fun StatusLine(state: UiState) {
    val c = Grepp.colors
    val text = buildString {
        append(state.status)
        if (state.pending > 0 && !state.status.contains("queued")) append(" · ${state.pending} waiting to sync")
    }
    if (text.isNotBlank()) {
        Spacer(Modifier.height(6.dp))
        Text(text, color = if (state.unreadable.isNotEmpty()) c.stall else c.dim, style = androidx.compose.material3.MaterialTheme.typography.bodySmall)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun EntryCard(entry: ExerciseEntry, session: Session, all: List<Session>, onClick: () -> Unit) {
    val c = Grepp.colors
    val best = Analytics.allSets(entry.name, all.filter { it.date < session.date }).mapNotNull { s -> s.weight?.let { Analytics.epley(it, s.reps) } }.maxOrNull()
    Card(Modifier.fillMaxWidth(), onClick = onClick) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(prettyName(entry.name), style = androidx.compose.material3.MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            val top = entry.sets.mapNotNull { s -> s.weight?.let { Analytics.epley(it, s.reps) } }.maxOrNull()
            if (top != null) {
                Text("e1RM ${WorkSet.formatWeight(Math.round(top * 2) / 2.0)}", color = if (best != null && top > best) c.progress else c.dim,
                    style = androidx.compose.material3.MaterialTheme.typography.labelMedium)
            }
        }
        Spacer(Modifier.height(8.dp))
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            entry.sets.forEach { SetPill(it) }
        }
        entry.note?.let {
            Spacer(Modifier.height(6.dp))
            Text(it, color = c.dim, style = androidx.compose.material3.MaterialTheme.typography.bodySmall.copy(fontStyle = androidx.compose.ui.text.font.FontStyle.Italic))
        }
        Spacer(Modifier.height(8.dp))
        Text(entry.line(session.dateString), style = LogLineStyle.copy(color = c.dim, fontSize = androidx.compose.ui.unit.TextUnit(11f, androidx.compose.ui.unit.TextUnitType.Sp)), maxLines = 2)
    }
}

/** One row of the set editor: load ("82.5", "bw", "bw+5") and reps. */
private class SetRow(load: String, reps: String) {
    var load by mutableStateOf(load)
    var reps by mutableStateOf(reps)

    fun loadText(s: WorkSet) = when {
        s.weight != null -> WorkSet.formatWeight(s.weight)
        s.added != null && s.added > 0 -> "bw+" + WorkSet.formatWeight(s.added)
        else -> "bw"
    }

    /** The set this row reads as, through the file's own parser — so it is exactly what will be written. */
    fun toSet(): WorkSet? {
        val l = load.trim().replace(',', '.').replace(" ", "").ifEmpty { return null }
        val r = reps.trim().ifEmpty { return null }
        val set = WorkoutParser.parseSet("${l}x$r") ?: return null
        if (set.reps <= 0 || (set.weight != null && (!set.weight.isFinite() || set.weight < 0))) return null
        if (set.added != null && (!set.added.isFinite() || set.added < 0)) return null
        return set
    }

    companion object {
        fun of(s: WorkSet) = SetRow("", s.reps.toString()).apply { load = loadText(s) }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun EntryEditor(model: AppModel, state: UiState, entry: ExerciseEntry?, session: Session?, onClose: () -> Unit) {
    val c = Grepp.colors
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var name by remember { mutableStateOf(entry?.name ?: "") }
    val rows = remember { mutableStateListOf<SetRow>().apply { entry?.sets?.forEach { add(SetRow.of(it)) }; if (isEmpty()) add(SetRow("", "")) } }
    var note by remember { mutableStateOf(entry?.note ?: "") }
    var saving by remember { mutableStateOf(false) }
    val ref = remember(entry, session) { if (entry != null && session != null) LineRef.of(entry, session) else null }

    val known = remember(state.sessions) {
        (Analytics.lifts(state.sessions).map { it.name } + LiftNames.common).distinctBy { LiftNames.canonical(it) }
    }
    val last = if (name.isNotBlank()) model.lastEntry(name, state.date) else null
    val sets = rows.map { it.toSet() }
    val valid = name.isNotBlank() && sets.isNotEmpty() && sets.all { it != null }

    ModalBottomSheet(onDismissRequest = onClose, sheetState = sheet, containerColor = c.ground) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 24.dp).imePadding(),
        ) {
            Eyebrow(if (entry == null) "Add exercise" else "Edit")
            Text(if (name.isBlank()) "New lift" else prettyName(name), style = androidx.compose.material3.MaterialTheme.typography.headlineMedium)
            Text(shortDay(state.date), color = c.dim)
            Spacer(Modifier.height(12.dp))
            OutlinedTextField(
                value = name, onValueChange = { name = it.replace(' ', '-').lowercase() }, label = { Text("Exercise") },
                singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = entry == null,
            )
            if (entry == null) {
                val q = LiftNames.key(name)
                val shown = known.filter { q.isEmpty() || LiftNames.key(it).contains(q) }.take(12)
                LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.padding(top = 8.dp)) {
                    items(shown) { n -> SuggestionChip(onClick = { name = n }, label = { Text(prettyName(n)) }) }
                }
            }
            if (last != null && entry == null) {
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Eyebrow("Last time", color = c.dim)
                        Text(last.sets.joinToString(" ") { it.token }, style = LogLineStyle)
                    }
                    TextButton(onClick = { rows.clear(); last.sets.forEach { rows.add(SetRow.of(it)) } }) { Text("Same again") }
                }
            }
            Spacer(Modifier.height(14.dp))
            Eyebrow("Sets", color = c.dim)
            rows.forEachIndexed { i, row ->
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 6.dp)) {
                    Text("${i + 1}", color = c.dim, modifier = Modifier.width(22.dp))
                    OutlinedTextField(
                        value = row.load, onValueChange = { row.load = it }, label = { Text("kg or bw") }, singleLine = true,
                        isError = row.load.isNotBlank() && row.reps.isNotBlank() && row.toSet() == null,
                        modifier = Modifier.weight(1f),
                    )
                    Text(" × ", color = c.dim)
                    OutlinedTextField(
                        value = row.reps, onValueChange = { row.reps = it.filter(Char::isDigit) }, label = { Text("reps") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.width(90.dp),
                    )
                    IconButton(onClick = { if (rows.size > 1) rows.removeAt(i) }, enabled = rows.size > 1) {
                        Icon(Icons.Filled.Close, "Remove set", tint = c.dim, modifier = Modifier.size(18.dp))
                    }
                }
            }
            TextButton(onClick = {
                val prev = rows.lastOrNull()
                rows.add(SetRow(prev?.load ?: "", prev?.reps ?: ""))
            }) { Icon(Icons.Filled.Add, null); Spacer(Modifier.width(4.dp)); Text("Add set") }
            OutlinedTextField(value = note, onValueChange = { note = it.replace('\n', ' ') }, label = { Text("Note (optional)") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            Spacer(Modifier.height(16.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (entry != null && session != null) {
                    TextButton(onClick = {
                        saving = true
                        model.delete(entry, session) { ok -> saving = false; if (ok) onClose() }
                    }, enabled = !saving) { Text("Delete", color = c.accentInk) }
                }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = onClose) { Text("Cancel") }
                Button(onClick = {
                    saving = true
                    val cleanNote = note.trim().split(Regex(" +")).filter { it.isNotEmpty() && WorkoutParser.parseSet(it) == null }.joinToString(" ")
                    val e = ExerciseEntry(
                        name = LiftNames.key(name).ifEmpty { name.trim() },
                        sets = sets.filterNotNull(),
                        // Cleared on an edit is "", not null: null would keep the old line's note.
                        note = cleanNote.ifEmpty { if (entry != null) "" else null },
                    )
                    // An edit keeps the name as the file spelled it.
                    val out = if (entry != null) e.copy(name = entry.name) else e
                    model.commit(out, state.date, ref) { ok -> saving = false; if (ok) onClose() }
                }, enabled = valid && !saving && !state.busy) { Text("Save") }
            }
        }
    }
}
