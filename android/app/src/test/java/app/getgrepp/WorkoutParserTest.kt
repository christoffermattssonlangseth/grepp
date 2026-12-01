package app.getgrepp

import app.getgrepp.core.Day
import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.WorkSet
import app.getgrepp.core.WorkoutParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Ported from Tests/LiftLogCoreTests/WorkoutParserTests.swift and WriteSafetyTests.swift. */
class WorkoutParserTest {

    private fun set(w: Double?, a: Double?, r: Long) = WorkSet(w, a, r)

    // ---------------------------------------------------------------- parseSet

    @Test fun parseSetWeighted() {
        val s = WorkoutParser.parseSet("82.5x8")!!
        assertEquals(82.5, s.weight!!, 0.0)
        assertNull(s.added)
        assertEquals(8L, s.reps)
        assertFalse(s.isBodyweight)
    }

    @Test fun parseSetBodyweight() {
        val s = WorkoutParser.parseSet("bwx6")!!
        assertNull(s.weight); assertNull(s.added); assertEquals(6L, s.reps); assertTrue(s.isBodyweight)
    }

    @Test fun parseSetBodyweightPlusAddedLoad() {
        val s = WorkoutParser.parseSet("bw+5x8")!!
        assertNull(s.weight); assertEquals(5.0, s.added!!, 0.0); assertEquals(8L, s.reps); assertTrue(s.isBodyweight)
    }

    @Test fun parseSetRejectsGarbage() {
        for (t in listOf("", "82.5", "x8", "abc", "bw+xx8")) assertNull("expected null for $t", WorkoutParser.parseSet(t))
    }

    // ------------------------------------------------------------ token round-trip

    @Test fun tokenSerialization() {
        assertEquals("82.5x8", set(82.5, null, 8).token)
        assertEquals("100x5", set(100.0, null, 5).token)
        assertEquals("bwx6", set(null, null, 6).token)
        assertEquals("bw+5x8", set(null, 5.0, 8).token)
        assertEquals("bwx6", set(null, 0.0, 6).token)
    }

    @Test fun fractionalWeightFormatsToOneDecimal() {
        assertEquals("82.5x8", set(82.5, null, 8).token)
        assertEquals("82.5x8", set(82.50000001, null, 8).token)
    }

    // ---------------------------------------------------------- parse / serialize

    private val sample = "2026-08-01 squat 80x8 80x8 80x8\n2026-08-01 chin-ups bwx6 bw+5x6\n\n2026-08-03 deadlift 100x5"

    @Test fun parseGroupsLinesByDate() {
        val sessions = WorkoutParser.parse(sample)
        assertEquals(2, sessions.size)
        val day1 = sessions[0]
        assertEquals("2026-08-01", day1.dateString)
        assertEquals(listOf("squat", "chin-ups"), day1.exercises.map { it.name })
        assertEquals(3, day1.exercises[0].sets.size)
        assertEquals(5.0, day1.exercises[1].sets[1].added!!, 0.0)
        assertEquals("deadlift", sessions[1].exercises.first().name)
    }

    @Test fun parseSkipsMalformedLines() {
        val sessions = WorkoutParser.parse("not a workout line\n2026-08-01 squat 80x8\n2026-08-01 squat\n")
        assertEquals(1, sessions.size)
        assertEquals(1, sessions[0].exercises.size)
        assertEquals(1, sessions[0].exercises[0].sets.size)
    }

    @Test fun serializeIsSortedAndSeparatedByBlankLines() {
        assertEquals(sample + "\n", WorkoutParser.serialize(WorkoutParser.parse(sample)))
    }

    @Test fun parseSerializeRoundTripIsStable() {
        val once = WorkoutParser.serialize(WorkoutParser.parse(sample))
        assertEquals(once, WorkoutParser.serialize(WorkoutParser.parse(once)))
    }

    @Test fun lastEntryFindsMostRecentPriorSession() {
        val sessions = WorkoutParser.parse(sample)
        assertEquals(3, WorkoutParser.lastEntry("squat", sessions, Day.parse("2026-08-05")!!)?.sets?.size)
        assertNull(WorkoutParser.lastEntry("squat", sessions, Day.parse("2026-07-01")!!))
    }

    // ---------------------------------------------------------- nothing lost quietly

    @Test fun windowsLineEndingsAndABOMDontEatTheLastSet() {
        val text = "﻿2026-09-01 squat 100x5 100x5\r\n2026-09-01 bench 60x8\r\n"
        val sessions = WorkoutParser.parse(text)
        assertEquals(1, sessions.size)
        assertEquals(listOf("squat", "bench"), sessions[0].exercises.map { it.name })
        assertEquals(2, sessions[0].exercises[0].sets.size)
        assertEquals(1, sessions[0].exercises[1].sets.size)
        assertTrue(WorkoutParser.unreadableLines(text).isEmpty())
    }

    @Test fun aMultiWordNameIsOneLiftWithDashes() {
        val sessions = WorkoutParser.parse("2026-09-01 bench press 60x5 60x5\n2026-09-01 leg press 100x10")
        assertEquals(listOf("bench-press", "leg-press"), sessions[0].exercises.map { it.name })
        assertEquals(2, sessions[0].exercises[0].sets.size)
    }

    @Test fun unreadableLinesAreNamedNotDropped() {
        val text = "2026-09-01 squat 100x5\n\n# a note\nyesterday bench 60x8\n2026-09-02 row 50x\n2026-09-02 row 50x8"
        val bad = WorkoutParser.unreadableLines(text)
        assertEquals(listOf(3, 4, 5), bad.map { it.number })
        assertEquals("# a note", bad[0].text)
        assertEquals(listOf("squat", "row"), WorkoutParser.parse(text).flatMap { it.exercises }.map { it.name })
    }

    // ---------------------------------------------------------- weights, notes, endings, dates

    @Test fun weightsKeepTwoDecimalsAndTrimZeros() {
        assertEquals("1.25", WorkSet.formatWeight(1.25))
        assertEquals("81.25", WorkSet.formatWeight(81.25))
        assertEquals("82.5", WorkSet.formatWeight(82.5))
        assertEquals("82.5", WorkSet.formatWeight(82.50000001))
        assertEquals("100", WorkSet.formatWeight(100.0))
        assertEquals("100", WorkSet.formatWeight(99.999))
        assertEquals("bw+1.25x8", set(null, 1.25, 8).token)
    }

    @Test fun aQuarterKiloRoundTripsThroughTheFile() {
        val s = set(81.25, null, 5)
        assertEquals(s, WorkoutParser.parseSet(s.token))
        assertEquals(81.25, WorkSet.formatWeight(81.25).toDouble(), 0.0)
    }

    @Test fun anEditedLineKeepsItsNote() {
        val sessions = WorkoutParser.parse("2026-08-03 squat 100x5 felt heavy\n").toMutableList()
        assertEquals("felt heavy", sessions[0].exercises[0].note)
        assertEquals(1, sessions[0].exercises[0].sets.size)
        val edited = ExerciseEntry("squat", listOf(set(100.0, null, 5), set(100.0, null, 4)))
        WorkoutParser.merge(edited, "2026-08-03", null, sessions)
        assertEquals("2026-08-03 squat 100x5 100x4 felt heavy\n", WorkoutParser.serialize(sessions))
    }

    @Test fun crlfFileStaysCRLF() {
        val file = "2026-08-03 squat 100x5\r\n2026-08-03 bench 60x8\r\n\r\n2026-08-05 deadlift 140x3\r\n"
        val ending = WorkoutParser.lineEnding(file)
        assertEquals("\r\n", ending)
        assertEquals(file, WorkoutParser.serialize(WorkoutParser.parse(file), ending))
        assertEquals("\n", WorkoutParser.lineEnding("2026-08-03 squat 100x5\n"))
    }

    @Test fun oneDayWrittenTwoWaysIsOneSession() {
        val sessions = WorkoutParser.parse("2026-8-3 squat 100x5\n2026-08-03 bench 60x8\n")
        assertEquals(1, sessions.size)
        assertEquals(listOf("squat", "bench"), sessions[0].exercises.map { it.name })
        assertEquals("2026-08-03", sessions[0].dateString)
    }

    @Test fun unionKeepsBothDevicesLines() {
        val a = "2026-08-03 squat 100x5\n2026-08-03 bench 60x8\n"
        val b = "2026-08-03 squat 100x5\n2026-08-04 row 70x8\n"
        assertEquals(a + "2026-08-04 row 70x8\n", WorkoutParser.union(a, b))
        assertEquals(a, WorkoutParser.union(a, a))
        assertEquals(
            "2026-08-03 squat 100x5\n2026-08-03 squat 100x5\n",
            WorkoutParser.union("2026-08-03 squat 100x5", "2026-08-03 squat 100x5\n2026-08-03 squat 100x5\n"),
        )
    }

    // ---------------------------------------------------------- WriteSafetyTests.swift

    private val file = "2026-08-30 bench press 60x5  60x5\n2026-08-30 Squat 100x5\n\n2026-09-01 chin-ups bwx8\n"

    private fun entry(name: String, tokens: String) = ExerciseEntry(name, tokens.split(" ").map { WorkoutParser.parseSet(it)!! })

    @Test fun untouchedLinesComeBackByteForByte() {
        val sessions = WorkoutParser.parse(file)
        assertEquals(file, WorkoutParser.serialize(sessions))
        assertEquals("bench-press", sessions[0].exercises[0].name)
    }

    @Test fun onlyTheLineThatWasSavedIsRewritten() {
        val sessions = WorkoutParser.parse(file).toMutableList()
        WorkoutParser.merge(entry("squat", "105x5 105x5"), "2026-08-30", null, sessions)
        assertEquals(
            "2026-08-30 bench press 60x5  60x5\n2026-08-30 squat 105x5 105x5\n\n2026-09-01 chin-ups bwx8\n",
            WorkoutParser.serialize(sessions),
        )
    }

    @Test fun aMovedLineIsRewrittenWithItsNewDate() {
        val sessions = WorkoutParser.parse(file).toMutableList()
        WorkoutParser.move("squat", "2026-08-30", null, "2026-08-31", sessions)
        assertEquals(
            "2026-08-30 bench press 60x5  60x5\n\n2026-08-31 Squat 100x5\n\n2026-09-01 chin-ups bwx8\n",
            WorkoutParser.serialize(sessions),
        )
    }

    @Test fun oneLiftIsOneLineWhateverItIsCalled() {
        val sessions = WorkoutParser.parse("2026-09-01 bench-press 80x5\n").toMutableList()
        WorkoutParser.merge(entry("bench", "82.5x5"), "2026-09-01", null, sessions)
        assertEquals(1, sessions[0].exercises.size)
        assertEquals("2026-09-01 bench 82.5x5\n", WorkoutParser.serialize(sessions))
        WorkoutParser.remove("Bench Press", "2026-09-01", null, sessions)
        assertTrue(sessions.isEmpty())
    }

    @Test fun aLogReadTwiceIsEqualToItself() {
        assertEquals(WorkoutParser.parse(file), WorkoutParser.parse(file))
        assertNotEquals(WorkoutParser.parse(file), WorkoutParser.parse(file + "2026-09-02 squat 100x5\n"))
    }
}
