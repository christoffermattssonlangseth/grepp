package app.getgrepp.core

import java.time.LocalDate

/**
 * Reads and writes the plain-text `training.md` format. A line-for-line port
 * of LiftLog/Core/WorkoutParser.swift and the merge half of
 * LiftLog/Core/PendingWrites.swift: a file either phone writes must read the
 * same on the other, and a save must change only the line it means to.
 *
 *     2026-08-30 deadlift 82.5x8 82.5x8 82.5x8
 *     2026-08-30 chin-ups bwx6 bwx6 bwx6
 */
object WorkoutParser {

    data class ParsedLine(val key: String, val date: LocalDate, val entry: ExerciseEntry)
    data class Unreadable(val number: Int, val text: String)

    fun parse(text: String): List<Session> {
        val byDate = LinkedHashMap<String, Session>()
        for (line in lines(text)) {
            if (line.isEmpty()) continue
            val parsed = parseLine(line) ?: continue
            val existing = byDate[parsed.key]
            byDate[parsed.key] = existing?.copy(exercises = existing.exercises + parsed.entry)
                ?: Session(parsed.date, listOf(parsed.entry))
        }
        return byDate.values.sortedBy { it.date }
    }

    /**
     * The file's lines, trimmed, with a Windows line ending or a byte-order
     * mark stripped rather than left to poison the last token of every line.
     */
    fun lines(text: String): List<String> {
        var t = text
        if (t.startsWith("﻿")) t = t.substring(1)
        t = t.replace("\r\n", "\n").replace("\r", "\n")
        // Kotlin's split keeps empties, like Swift's omittingEmptySubsequences: false.
        return t.split("\n").map { SwiftText.trimmingWhitespaceAndNewlines(it) }
    }

    /**
     * One line as (day key, its date, the entry), or null when it isn't a log
     * line. The name is every token before the first set, joined with "-".
     */
    fun parseLine(line: String): ParsedLine? {
        val tokens = SwiftText.splitOnSpaces(line)
        if (tokens.size < 3) return null
        val date = Day.parse(tokens[0]) ?: return null
        val firstSet = (2 until tokens.size).firstOrNull { parseSet(tokens[it]) != null } ?: return null
        val name = tokens.subList(1, firstSet).joinToString("-")
        val rest = tokens.subList(firstSet, tokens.size)
        val sets = rest.mapNotNull { parseSet(it) }
        val words = rest.filter { parseSet(it) == null }
        if (name.isEmpty() || sets.isEmpty()) return null
        val key = Day.key(date)
        return ParsedLine(
            key, date,
            ExerciseEntry(name = name, sets = sets, raw = line, note = if (words.isEmpty()) null else words.joinToString(" ")),
        )
    }

    /**
     * Non-blank lines the parser would drop, with their 1-based numbers. A save
     * rewrites the file from what was parsed, so these must be known first.
     */
    fun unreadableLines(text: String): List<Unreadable> =
        lines(text).mapIndexedNotNull { i, line ->
            if (line.isEmpty() || parseLine(line) != null) null else Unreadable(i + 1, line)
        }

    /** Parse a single token like "46.5x8", "bwx3" or "bw+5x8". */
    fun parseSet(token: String): WorkSet? {
        val parts = SwiftText.split(token.lowercase(java.util.Locale.ROOT), 'x'.code)
        if (parts.size != 2) return null
        val reps = SwiftDouble.parseInt(parts[1]) ?: return null
        val load = parts[0]
        if (load == "bw") return WorkSet(weight = null, added = null, reps = reps)
        if (load.startsWith("bw+")) {
            val added = SwiftDouble.parse(load.substring(3)) ?: return null
            return WorkSet(weight = null, added = added, reps = reps)
        }
        val weight = SwiftDouble.parse(load) ?: return null
        return WorkSet(weight = weight, added = null, reps = reps)
    }

    /**
     * Sessions back to the file format (ascending date, blank line between
     * dates), with the line ending the file already uses.
     */
    fun serialize(sessions: List<Session>, lineEnding: String = "\n"): String =
        sessions.sortedBy { it.date }.joinToString(lineEnding + lineEnding) { session ->
            session.exercises.joinToString(lineEnding) { it.line(session.dateString) }
        } + lineEnding

    /** "\r\n" for a file written on Windows, else "\n". */
    fun lineEnding(text: String): String = if (text.contains("\r\n")) "\r\n" else "\n"

    /** `base` with every line of `other` it lacks appended. */
    fun union(base: String, other: String): String {
        val counts = HashMap<String, Int>()
        for (line in lines(base)) if (line.isNotEmpty()) counts.merge(SwiftText.canon(line), 1, Int::plus)
        val extra = mutableListOf<String>()
        for (line in lines(other)) {
            if (line.isEmpty()) continue
            val k = SwiftText.canon(line)
            val n = counts[k]
            if (n != null && n > 0) counts[k] = n - 1 else extra.add(line)
        }
        if (extra.isEmpty()) return base
        val ending = lineEnding(if (base.isEmpty()) other else base)
        var out = base
        if (out.isNotEmpty() && !out.endsWith("\n") && !out.endsWith("\r\n")) out += ending
        return out + extra.joinToString(ending) + ending
    }

    /** Most recent prior entry for an exercise, for "last time" suggestions. */
    fun lastEntry(name: String, sessions: List<Session>, before: LocalDate): ExerciseEntry? =
        sessions.filter { it.date < before }
            .sortedByDescending { it.date }
            .firstNotNullOfOrNull { s -> s.exercises.firstOrNull { LiftNames.matches(it.name, name) } }

    // ---------------------------------------------------------------- merging

    private fun MutableList<Session>.indexOfDay(key: String) = indexOfFirst { it.dateString == key }

    private fun MutableList<Session>.insertSorted(session: Session) {
        add(session)
        // Stable, like Swift's sort, and no two sessions share a day.
        sortBy { it.date }
    }

    /**
     * Insert or replace an exercise entry, keyed by day + the lift under any
     * of its spellings. With a `target`, the line replaced is that one and no
     * other; a target no longer in the file adds the entry as a line of its own.
     */
    fun merge(entry: ExerciseEntry, onDay: String, replacing: LineRef? = null, base: MutableList<Session>) {
        val idx = base.indexOfDay(onDay)
        if (idx < 0) {
            val date = Day.parse(onDay) ?: return
            base.insertSorted(Session(date, listOf(entry)))
            return
        }
        val exercises = base[idx].exercises.toMutableList()
        val exIdx: Int? = if (replacing != null && replacing.day == onDay) {
            replacing.index(exercises)
        } else {
            exercises.indexOfFirst { LiftNames.matches(it.name, entry.name) }.takeIf { it >= 0 }
        }
        if (exIdx != null) exercises[exIdx] = keepingNote(entry, exercises[exIdx]) else exercises.add(entry)
        base[idx] = base[idx].copy(exercises = exercises)
    }

    /** The new entry with the old line's note, when it brings none of its own. */
    private fun keepingNote(entry: ExerciseEntry, old: ExerciseEntry): ExerciseEntry =
        if (entry.raw == null && entry.note == null) entry.copy(note = old.note) else entry

    private fun ensureDay(key: String, base: MutableList<Session>): Int? {
        if (base.indexOfDay(key) < 0) {
            val date = Day.parse(key) ?: return null
            base.insertSorted(Session(date, emptyList()))
        }
        return base.indexOfDay(key).takeIf { it >= 0 }
    }

    /** Several lines onto one day: each replaces a same-named line that was there before. */
    private fun mergeBatch(entries: List<ExerciseEntry>, onDay: String, base: MutableList<Session>) {
        if (entries.isEmpty()) return
        val idx = ensureDay(onDay, base) ?: return
        val exercises = base[idx].exercises.toMutableList()
        val existing = exercises.size
        val taken = HashSet<Int>()
        for (entry in entries) {
            val i = (0 until existing).firstOrNull { it !in taken && LiftNames.matches(exercises[it].name, entry.name) }
            if (i != null) {
                exercises[i] = entry
                taken.add(i)
            } else {
                exercises.add(entry)
            }
        }
        base[idx] = base[idx].copy(exercises = exercises)
    }

    /** Lines onto a day beside what it has; a line already there as often as the batch has it adds nothing. */
    private fun addAlongside(entries: List<ExerciseEntry>, onDay: String, base: MutableList<Session>) {
        if (entries.isEmpty()) return
        val idx = ensureDay(onDay, base) ?: return
        val exercises = base[idx].exercises.toMutableList()
        val standing = HashMap<String, Int>()
        for (e in exercises) standing.merge(SwiftText.canon(e.line(onDay)), 1, Int::plus)
        for (entry in entries) {
            val line = SwiftText.canon(entry.line(onDay))
            val n = standing[line]
            if (n != null && n > 0) standing[line] = n - 1 else exercises.add(entry)
        }
        base[idx] = base[idx].copy(exercises = exercises)
    }

    /**
     * Remove an exercise from a day. With a `target`, only that line; without,
     * every line of the lift. Drops the day if it empties.
     */
    fun remove(name: String, onDay: String, line: LineRef? = null, base: MutableList<Session>) {
        val idx = base.indexOfDay(onDay)
        if (idx < 0) return
        val exercises = base[idx].exercises.toMutableList()
        if (line != null && line.day == onDay) {
            val exIdx = line.exactIndex(exercises) ?: return
            exercises.removeAt(exIdx)
        } else {
            exercises.removeAll { LiftNames.matches(it.name, name) }
        }
        if (exercises.isEmpty()) base.removeAt(idx) else base[idx] = base[idx].copy(exercises = exercises)
    }

    /**
     * Move an exercise, or every exercise of the day when `name` is null, to
     * another day. A moved line carries a new date, so it is rewritten.
     */
    fun move(name: String?, onDay: String, line: LineRef? = null, toDay: String, base: MutableList<Session>) {
        if (toDay == onDay) return
        val idx = base.indexOfDay(onDay)
        if (idx < 0) return
        val exercises = base[idx].exercises.toMutableList()
        val indices: List<Int> = if (name != null && line != null && line.day == onDay) {
            listOfNotNull(line.exactIndex(exercises))
        } else {
            exercises.indices.filter { i -> name?.let { LiftNames.matches(exercises[i].name, it) } ?: true }
        }
        if (indices.isEmpty()) return
        val moving = indices.map { exercises[it].rewritten }
        for (i in indices.reversed()) exercises.removeAt(i)
        if (exercises.isEmpty()) base.removeAt(idx) else base[idx] = base[idx].copy(exercises = exercises)
        mergeBatch(moving, toDay, base)
    }

    data class ImportCollision(val day: String, val existing: ExerciseEntry, val incoming: ExerciseEntry)

    fun importCollisions(incoming: List<Session>, existing: List<Session>): List<ImportCollision> {
        val out = mutableListOf<ImportCollision>()
        for (session in incoming) {
            val day = session.dateString
            val there = existing.firstOrNull { it.dateString == day } ?: continue
            val taken = HashSet<Int>()
            for (entry in session.exercises) {
                val i = there.exercises.indices.firstOrNull { it !in taken && LiftNames.matches(there.exercises[it].name, entry.name) }
                    ?: continue
                taken.add(i)
                if (!SwiftText.same(there.exercises[i].line(day), entry.line(day))) {
                    out.add(ImportCollision(day, there.exercises[i], entry))
                }
            }
        }
        return out
    }

    /** Apply one pending write to a session list. */
    fun apply(write: PendingWrite, base: MutableList<Session>) {
        if (write.cautious) return applyCautiously(write, base)
        when (val op = write.operation) {
            is Operation.Upsert -> merge(op.entry, write.day, write.target, base)
            is Operation.Delete -> remove(op.name, write.day, write.target, base)
            is Operation.Move -> move(op.name, write.day, write.target, op.toDay, base)
            is Operation.Merge -> op.sessions.forEach { mergeBatch(it.exercises, it.dateString, base) }
            is Operation.ImportAlongside -> op.sessions.forEach { addAlongside(it.exercises, it.dateString, base) }
        }
    }

    private fun applyCautiously(write: PendingWrite, base: MutableList<Session>) {
        val day = base.firstOrNull { it.dateString == write.day }?.exercises ?: emptyList()
        fun lineStands(target: LineRef?): Boolean {
            if (target == null || target.day != write.day) return false
            return target.exactIndex(day) != null
        }
        when (val op = write.operation) {
            is Operation.Upsert -> {
                if (write.target != null) {
                    if (!lineStands(write.target)) return
                } else if (day.any { LiftNames.matches(it.name, op.entry.name) }) return
                merge(op.entry, write.day, write.target, base)
            }
            is Operation.Delete -> {
                if (!lineStands(write.target)) return
                remove(op.name, write.day, write.target, base)
            }
            is Operation.Move -> {
                if (op.name != null && !lineStands(write.target)) return
                move(op.name, write.day, write.target, op.toDay, base)
            }
            is Operation.Merge -> op.sessions.forEach { addAlongside(it.exercises, it.dateString, base) }
            is Operation.ImportAlongside -> op.sessions.forEach { addAlongside(it.exercises, it.dateString, base) }
        }
    }

    /** Replay a queue of pending writes on top of a base, in order. */
    fun applying(writes: List<PendingWrite>, sessions: List<Session>): List<Session> {
        val base = sessions.toMutableList()
        for (w in writes) apply(w, base)
        return base
    }
}
