package app.getgrepp

import app.getgrepp.core.Analytics
import app.getgrepp.core.Day
import app.getgrepp.core.FileDestination
import app.getgrepp.core.LiftNames
import app.getgrepp.core.WorkSet
import app.getgrepp.core.WorkoutParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The places Kotlin's defaults differ from Swift's and the port had to be
 * explicit. Each case states what iOS does.
 */
class SwiftCompatTest {

    @Test fun numbersParseLikeSwiftsDouble() {
        // Java would take these; Swift's Double(String) does not.
        for (t in listOf("100dx5", "100fx5", " 100x5", "100 x5", "100\tx5", "0x10x5", "1_000x5", "٥x5", "5x٥")) {
            assertNull(t, WorkoutParser.parseSet(t))
        }
        // Swift takes these.
        assertEquals(0.5, WorkoutParser.parseSet(".5x5")!!.weight!!, 0.0)
        assertEquals(5.0, WorkoutParser.parseSet("5.x5")!!.weight!!, 0.0)
        assertEquals(1000.0, WorkoutParser.parseSet("1e3x5")!!.weight!!, 0.0)
        assertEquals(5L, WorkoutParser.parseSet("100x+5")!!.reps)
        assertEquals(-5L, WorkoutParser.parseSet("100x-5")!!.reps)
        assertTrue(WorkoutParser.parseSet("infx5")!!.weight!!.isInfinite())
        assertTrue(WorkoutParser.parseSet("NaNx5")!!.weight!!.isNaN())
        // Uppercase X and BW: the token is lowercased first.
        assertEquals(WorkSet(null, 5.0, 8), WorkoutParser.parseSet("BW+5X8"))
        // Swift's split omits empty pieces.
        assertEquals(WorkSet(82.5, null, 8), WorkoutParser.parseSet("82.5xx8"))
        // Swift's Int is 64-bit.
        assertEquals(3_000_000_000L, WorkoutParser.parseSet("100x3000000000")!!.reps)
    }

    @Test fun weightsRoundLikePrintf() {
        // %.2f rounds the exact binary value, ties to even; Java's String.format would give 0.13 and 1.01.
        assertEquals("0.12", WorkSet.formatWeight(0.125))
        assertEquals("1", WorkSet.formatWeight(1.005))
        assertEquals("2.67", WorkSet.formatWeight(2.675))
        assertEquals("0", WorkSet.formatWeight(-0.0))
        assertEquals("-2.5", WorkSet.formatWeight(-2.5))
        assertEquals("inf", WorkSet.formatWeight(Double.POSITIVE_INFINITY))
        assertEquals("nan", WorkSet.formatWeight(Double.NaN))
        assertEquals("1e+30", WorkSet.formatWeight(1e30))
        assertEquals("1000000000.0", WorkSet.formatWeight(1e9))
    }

    @Test fun daysParseLikeDateFormatter() {
        assertEquals("2026-08-03", Day.key(Day.parse("2026-8-3")!!))
        assertNull(Day.parse("2026-02-30"))
        assertNull(Day.parse("2026-13-01"))
        assertNull(Day.parse("2026/08/03"))
        assertNull(Day.parse("yesterday"))
        assertNull(Day.parse("0000-01-01"))
        assertNull(Day.parse("26-08-03")) // iOS reads year 26; Android leaves it to the lifter
        assertNotNull(Day.parse("2024-02-29"))
    }

    @Test fun onlyAPlainSpaceSplitsTokens() {
        // A tab or a no-break space is part of a token, as in Swift; the line still trims them at the ends.
        val s = WorkoutParser.parse(" 2026-09-01 squat 100x5\t\n")
        assertEquals(1, s.size)
        assertEquals("2026-09-01 squat 100x5", s[0].exercises[0].raw)
        assertTrue(WorkoutParser.unreadableLines("2026-09-01\tsquat 100x5").isNotEmpty())
        // A space a combining mark clings to is one character to Swift: not a separator.
        assertEquals(listOf("2026-09-01", "squat ́x", "100x5"), app.getgrepp.core.SwiftText.splitOnSpaces("2026-09-01 squat ́x 100x5"))
    }

    @Test fun trimmingIsFoundationsWhitespace() {
        // U+001F is whitespace to Java, not to Foundation: the line is not trimmed of it.
        assertEquals("\u001F2026-09-01 squat 100x5", WorkoutParser.lines("\u001F2026-09-01 squat 100x5 ")[0])
        assertEquals("2026-09-01 squat 100x5", WorkoutParser.lines(" 2026-09-01 squat 100x5\u0085")[0])
    }

    @Test fun lonelyCarriageReturnsAreLineBreaks() {
        val s = WorkoutParser.parse("2026-09-01 squat 100x5\r2026-09-01 bench 60x5")
        assertEquals(2, s[0].exercises.size)
    }

    @Test fun precomposedAndDecomposedNamesAreOneLift() {
        assertTrue(LiftNames.matches("préss", "préss"))
        assertEquals("over-head-press", LiftNames.canonical(" OHP "))
        assertEquals("bench-press", LiftNames.canonical("Bench_press"))
    }

    @Test fun destinationKeysMatchIOS() {
        val gh = FileDestination.github("Me", "lifts|log", "main", "logs/100%.md")
        assertEquals("dest2|github|me|lifts%7Clog|main|logs/100%25.md|pending", gh.key(FileDestination.Kind.PENDING))
        for (k in FileDestination.Kind.entries) assertEquals(gh.key(k), FileDestination.parse(gh.key(k))!!.first.key(k))
        val drive = FileDestination.drive("01234567890123456789", "training.md")
        assertEquals("dest2|drive|01234567890123456789|||training.md|log", drive.key(FileDestination.Kind.LOG))
        // Another Google account is another queue.
        assertNotEquals(drive.key(FileDestination.Kind.PENDING), FileDestination.drive("other", "training.md").key(FileDestination.Kind.PENDING))
        assertEquals("notes/goals.md", FileDestination.normalize(" ./notes//goals.md/ "))
        assertEquals("training.md", FileDestination.normalize("notes/../training.md"))
        assertEquals("../x.md", FileDestination.normalize("../x.md"))
        assertTrue(!FileDestination.local("../x.md").isValid)
        assertEquals("main", FileDestination.github("o", "r", " ", "t.md").branch)
        assertEquals(FileDestination.github("Me", "Training", "main", "training.md").key(FileDestination.Kind.LOG),
            FileDestination.github(" me ", "training", "main", "training.md").key(FileDestination.Kind.LOG))
    }

    @Test fun epleyAndSeries() {
        assertEquals(100.0, Analytics.epley(100.0, 1), 0.0)
        assertEquals(100.0 * (1 + 5.0 / 30), Analytics.epley(100.0, 5), 1e-9)
        assertEquals(Analytics.epley(100.0, 12), Analytics.epley(100.0, 20), 0.0)
        val sessions = WorkoutParser.parse(
            "2026-08-01 squat 100x5\n2026-08-08 squat 100x5\n2026-08-15 squat 105x5\n2026-08-22 squat 102.5x5\n2026-08-29 squat 110x5\n",
        )
        val series = Analytics.series("squat", Analytics.Metric.TOP_SET, sessions, Day.parse("2026-09-01")!!)
        assertEquals(listOf(false, false, true, false, true), series.map { it.isRecord })
        val two = WorkoutParser.parse("2026-09-01 squat 100x5 100x5\n2026-09-01 squat 120x3\n")
        val s2 = Analytics.series("squat", Analytics.Metric.TOP_SET, two, Day.parse("2026-09-02")!!)
        assertEquals(listOf(120.0), s2.map { it.value })
        assertEquals("100x5 100x5 120x3", s2.first().tokens)
        val aliases = WorkoutParser.parse("2026-08-03 bench 80x5\n2026-08-10 Bench press 82.5x5\n2026-08-17 bench-press 85x5\n")
        assertEquals(listOf(80.0, 82.5, 85.0), Analytics.series("bench", Analytics.Metric.TOP_SET, aliases, Day.parse("2026-09-01")!!).map { it.value })
        // A typo'd future date stays off the chart.
        assertTrue(Analytics.series("squat", Analytics.Metric.ONE_REP_MAX, WorkoutParser.parse("2099-01-01 squat 100x5"), Day.parse("2026-09-01")!!).isEmpty())
    }
}
