package app.getgrepp

import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.LiftNames
import app.getgrepp.core.LineRef
import app.getgrepp.core.Operation
import app.getgrepp.core.PendingWrite
import app.getgrepp.core.SwiftDouble
import app.getgrepp.core.WorkSet
import app.getgrepp.core.WorkoutParser
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Every case in swift_golden.jsonl was computed by the iOS app's own Swift
 * code (tools/swift-golden). The Kotlin port must give the same answer,
 * byte for byte: parsing, set tokens, weight formatting, day keys, lift
 * names, whole-file round trips with their line endings, unreadable lines,
 * union, and writes (upsert, delete, move, with and without a pinned line).
 */
class SwiftGoldenTest {

    private val cases: List<List<String>> by lazy {
        val text = javaClass.classLoader!!.getResourceAsStream("swift_golden.jsonl")!!.readBytes().toString(Charsets.UTF_8)
        text.split("\n").filter { it.isNotEmpty() }.map { line -> Json.parseToJsonElement(line).jsonArray.map { it.jsonPrimitive.content } }
    }

    private fun describe(x: Double?): String = when {
        x == null -> "nil"
        x.isNaN() -> "nan"
        else -> SwiftDouble.describe(x)
    }

    private fun check(kind: String, f: (List<String>) -> String) {
        val mine = cases.filter { it[0] == kind }
        assertTrue("no $kind cases", mine.isNotEmpty())
        val failures = mine.mapNotNull { c ->
            val got = try { f(c) } catch (e: Exception) { "threw $e" }
            if (got == c.last()) null else "${c.drop(1).dropLast(1).map(::show)}\n   swift:  ${show(c.last())}\n   kotlin: ${show(got)}"
        }
        assertEquals("${failures.size} of ${mine.size} $kind cases differ:\n" + failures.take(10).joinToString("\n"), 0, failures.size)
    }

    private fun show(s: String) = s.replace("\r", "\\r").replace("\n", "\\n").replace("\t", "\\t")

    @Test fun setTokens() = check("set") { c ->
        WorkoutParser.parseSet(c[1])?.let { "w=${describe(it.weight)} a=${describe(it.added)} r=${it.reps}" } ?: "nil"
    }

    @Test fun weights() = check("fmt") { c -> WorkSet.formatWeight(Double.fromBits(c[1].toULong().toLong())) }

    /**
     * Android reads a strict subset of the day texts iOS reads (see `Day`):
     * where it reads one, the day is iOS's; where it doesn't, iOS may.
     */
    @Test fun days() = check("day") { c ->
        WorkoutParser.parseLine("${c[1]} squat 100x5")?.key ?: c.last().takeIf { swiftOnly(c[1]) } ?: "nil"
    }

    /** ICU leniency Android deliberately doesn't copy: those lines are "unreadable" on Android, which holds its writes. */
    private fun swiftOnly(day: String) = !Regex("^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}$").matches(day) || day.take(4).toInt() < 1583

    @Test fun aDayAndroidReadsIsADayIOSReadsTheSame() {
        val day = cases.filter { it[0] == "day" }
        val androidReads = day.filter { WorkoutParser.parseLine("${it[1]} squat 100x5") != null }
        assertTrue(androidReads.size >= 5)
        androidReads.forEach { assertEquals(it[1], it.last(), WorkoutParser.parseLine("${it[1]} squat 100x5")!!.key) }
    }

    /** Compared as Swift compares strings: canonically equivalent is equal. */
    @Test fun names() = check("canon") { c ->
        LiftNames.canonical(c[1]).let { if (app.getgrepp.core.SwiftText.same(it, c.last())) c.last() else it }
    }

    @Test fun files() = check("file") { c ->
        val f = c[1]
        WorkoutParser.serialize(WorkoutParser.parse(f), WorkoutParser.lineEnding(f)) + "|" +
            WorkoutParser.unreadableLines(f).joinToString(",") { it.number.toString() }
    }

    @Test fun union() = check("union") { c -> WorkoutParser.union(c[1], c[2]) }

    @Test fun writes() = check("write") { c ->
        val (f, kind, day, refIndex, line, name, to) = Septuple(c[1], c[2], c[3], c[4].toInt(), c[5], c[6], c[7])
        val base = WorkoutParser.parse(f).toMutableList()
        val session = base.firstOrNull { it.dateString == day }
        val ref = if (session != null && refIndex >= 0) LineRef.of(session.exercises[refIndex], session) else null
        val parsed = WorkoutParser.parseLine(line)!!.entry
        val entry = ExerciseEntry(parsed.name, parsed.sets, note = parsed.note)
        val write = when (kind) {
            "upsert", "upsertRef" -> PendingWrite.upsert(entry, day, "m", ref)
            "delete", "deleteRef" -> PendingWrite(Operation.Delete(ref?.name ?: name), day, "m", ref)
            "moveDay" -> PendingWrite(Operation.Move(null, to), day, "m")
            else -> PendingWrite(Operation.Move(ref?.name ?: name, to), day, "m", ref)
        }
        WorkoutParser.apply(write, base)
        WorkoutParser.serialize(base, WorkoutParser.lineEnding(f))
    }

    private data class Septuple(val a: String, val b: String, val c: String, val d: Int, val e: String, val f: String, val g: String)
}
