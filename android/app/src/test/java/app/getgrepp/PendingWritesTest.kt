package app.getgrepp

import app.getgrepp.core.Day
import app.getgrepp.core.ExerciseEntry
import app.getgrepp.core.LineRef
import app.getgrepp.core.Operation
import app.getgrepp.core.PendingCodec
import app.getgrepp.core.PendingWrite
import app.getgrepp.core.Session
import app.getgrepp.core.WorkSet
import app.getgrepp.core.WorkoutParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Ported from PendingWritesTests.swift, ImportCollisionTests.swift and AuditFixTests.swift. */
class PendingWritesTest {

    private fun d(s: String) = Day.parse(s)!!
    private fun w(weight: Double?, reps: Long, added: Double? = null) = WorkSet(weight, added, reps)
    private fun entry(name: String, vararg sets: WorkSet) = ExerciseEntry(name, sets.toList())
    private fun up(e: ExerciseEntry, day: String, msg: String = "m", target: LineRef? = null) = PendingWrite.upsert(e, day, msg, target)

    // ---------------------------------------------------------------- merge

    @Test fun mergeAddsNewDateSorted() {
        val base = mutableListOf(Session(d("2026-08-10"), listOf(entry("squat", w(100.0, 5)))))
        WorkoutParser.merge(entry("bench", w(60.0, 8)), "2026-08-01", null, base)
        assertEquals(listOf("2026-08-01", "2026-08-10"), base.map { it.dateString })
    }

    @Test fun mergeAppendsExerciseToExistingDate() {
        val base = mutableListOf(Session(d("2026-08-01"), listOf(entry("squat", w(100.0, 5)))))
        WorkoutParser.merge(entry("bench", w(60.0, 8)), "2026-08-01", null, base)
        assertEquals(1, base.size)
        assertEquals(listOf("squat", "bench"), base[0].exercises.map { it.name })
    }

    @Test fun mergeReplacesSameExerciseSameDayCaseInsensitively() {
        val base = mutableListOf(Session(d("2026-08-01"), listOf(entry("Squat", w(100.0, 5)))))
        WorkoutParser.merge(entry("squat", w(110.0, 3)), "2026-08-01", null, base)
        assertEquals(1, base[0].exercises.size)
        assertEquals(110.0, base[0].exercises[0].sets.first().weight!!, 0.0)
    }

    // ---------------------------------------------------------------- queue

    @Test fun applyingReplaysWritesInOrder() {
        val writes = listOf(
            up(entry("squat", w(100.0, 5)), "2026-08-01"),
            up(entry("bench", w(60.0, 8)), "2026-08-01"),
            up(entry("squat", w(105.0, 5)), "2026-08-01"),
        )
        val r = WorkoutParser.applying(writes, emptyList())
        assertEquals(1, r.size)
        assertEquals(listOf("squat", "bench"), r[0].exercises.map { it.name })
        assertEquals(105.0, r[0].exercises[0].sets.first().weight!!, 0.0)
    }

    @Test fun applyingLayersOnTopOfExistingSessions() {
        val r = WorkoutParser.applying(listOf(up(entry("deadlift", w(140.0, 3)), "2026-08-02")), WorkoutParser.parse("2026-08-01 squat 100x5\n"))
        assertEquals(listOf("2026-08-01", "2026-08-02"), r.map { it.dateString })
    }

    @Test fun removeDropsExerciseAndEmptyDay() {
        val base = WorkoutParser.parse("2026-08-01 squat 100x5\n2026-08-01 bench 60x8\n").toMutableList()
        WorkoutParser.remove("squat", "2026-08-01", null, base)
        assertEquals(listOf("bench"), base[0].exercises.map { it.name })
        WorkoutParser.remove("BENCH", "2026-08-01", null, base)
        assertTrue(base.isEmpty())
    }

    @Test fun removeMissingIsNoOp() {
        val base = WorkoutParser.parse("2026-08-01 squat 100x5\n").toMutableList()
        WorkoutParser.remove("deadlift", "2026-08-01", null, base)
        WorkoutParser.remove("squat", "2026-09-09", null, base)
        assertEquals(1, base.size)
        assertEquals(1, base[0].exercises.size)
    }

    @Test fun applyingMixesUpsertsAndDeletes() {
        val writes = listOf(
            up(entry("squat", w(100.0, 5)), "2026-08-01"),
            up(entry("bench", w(60.0, 8)), "2026-08-01"),
            PendingWrite(Operation.Delete("squat"), "2026-08-01", "c"),
        )
        val r = WorkoutParser.applying(writes, emptyList())
        assertEquals(listOf("bench"), r[0].exercises.map { it.name })
    }

    // ---------------------------------------------------------------- move

    private fun twoDays() = mutableListOf(
        Session(d("2026-09-07"), listOf(entry("squat", w(100.0, 5)), entry("bench", w(60.0, 8)))),
        Session(d("2026-09-08"), listOf(entry("deadlift", w(140.0, 5)))),
    )

    @Test fun moveOneExerciseToAnotherDay() {
        val base = twoDays()
        WorkoutParser.move("Bench", "2026-09-07", null, "2026-09-08", base)
        assertEquals(listOf("2026-09-07", "2026-09-08"), base.map { it.dateString })
        assertEquals(listOf("squat"), base[0].exercises.map { it.name })
        assertEquals(listOf("deadlift", "bench"), base[1].exercises.map { it.name })
    }

    @Test fun moveWholeDayMergesAndDropsTheEmptyDay() {
        val base = twoDays()
        WorkoutParser.move(null, "2026-09-08", null, "2026-09-07", base)
        assertEquals(listOf("2026-09-07"), base.map { it.dateString })
        assertEquals(listOf("squat", "bench", "deadlift"), base[0].exercises.map { it.name })
    }

    @Test fun moveToNewDateCreatesItInOrder() {
        val base = twoDays()
        WorkoutParser.move(null, "2026-09-08", null, "2026-09-01", base)
        assertEquals(listOf("2026-09-01", "2026-09-07"), base.map { it.dateString })
        assertEquals(listOf("deadlift"), base[0].exercises.map { it.name })
    }

    @Test fun moveReplacesSameLiftOnTargetDay() {
        val base = twoDays()
        base[1] = base[1].copy(exercises = base[1].exercises + entry("squat", w(90.0, 5)))
        WorkoutParser.move("squat", "2026-09-07", null, "2026-09-08", base)
        assertEquals(listOf("deadlift", "squat"), base[1].exercises.map { it.name })
        assertEquals(100.0, base[1].exercises[1].sets.first().weight!!, 0.0)
    }

    @Test fun moveSameDayOrMissingIsNoOp() {
        val base = twoDays()
        val before = base.toList()
        WorkoutParser.move("squat", "2026-09-07", null, "2026-09-07", base)
        WorkoutParser.move("curl", "2026-09-07", null, "2026-09-08", base)
        WorkoutParser.move(null, "2026-09-09", null, "2026-09-08", base)
        assertEquals(before, base)
    }

    @Test fun mergeAddsWholeSessionsOntoTheirDays() {
        val base = twoDays()
        val brought = listOf(
            Session(d("2026-09-01"), listOf(entry("squat", w(90.0, 5)))),
            Session(d("2026-09-07"), listOf(entry("deadlift", w(130.0, 5)))),
        )
        WorkoutParser.apply(PendingWrite(Operation.Merge(brought), "2026-09-07", "Add 2 sessions"), base)
        assertEquals(listOf("2026-09-01", "2026-09-07", "2026-09-08"), base.map { it.dateString })
        assertEquals(listOf("squat", "bench", "deadlift"), base[1].exercises.map { it.name })
    }

    @Test fun pendingWriteCodecRoundTrip() {
        val original = listOf(
            up(entry("chin-ups", w(null, 6, 5.0)), "2026-08-01", "Log chin-ups 2026-08-01"),
            PendingWrite(Operation.Delete("squat"), "2026-08-02", "Delete squat 2026-08-02"),
            PendingWrite(Operation.Move(null, "2026-08-01"), "2026-08-02", "Move 2026-08-02 to 2026-08-01"),
            PendingWrite(Operation.Merge(listOf(Session(d("2026-07-30"), listOf(entry("squat", w(80.0, 5)))))), "2026-07-30", "Add 1 session"),
        )
        assertEquals(original, PendingCodec.decode(PendingCodec.encode(original)))
    }

    // ------------------------------------------------------- two lines of one lift on a day

    private val backOff = "2026-09-07 squat 100x5 100x5\n2026-09-07 bench 60x8\n2026-09-07 squat 80x8 80x8\n"
    private fun ref(base: List<Session>, i: Int) = LineRef.of(base[0].exercises[i], base[0])

    @Test fun editingTheSecondLineReplacesOnlyIt() {
        val base = WorkoutParser.parse(backOff).toMutableList()
        val target = ref(base, 2)
        assertEquals(1, target.occurrence)
        WorkoutParser.merge(entry("squat", w(80.0, 10)), "2026-09-07", target, base)
        assertEquals("2026-09-07 squat 100x5 100x5\n2026-09-07 bench 60x8\n2026-09-07 squat 80x10\n", WorkoutParser.serialize(base))
    }

    @Test fun deletingOneLineLeavesTheOther() {
        val base = WorkoutParser.parse(backOff).toMutableList()
        WorkoutParser.apply(PendingWrite(Operation.Delete("squat"), "2026-09-07", "d", ref(base, 0)), base)
        assertEquals("2026-09-07 bench 60x8\n2026-09-07 squat 80x8 80x8\n", WorkoutParser.serialize(base))
    }

    @Test fun movingOneLineMovesOnlyIt() {
        val base = WorkoutParser.parse(backOff).toMutableList()
        WorkoutParser.apply(PendingWrite(Operation.Move("squat", "2026-09-08"), "2026-09-07", "m", ref(base, 2)), base)
        assertEquals(listOf("2026-09-07", "2026-09-08"), base.map { it.dateString })
        assertEquals(listOf("squat", "bench"), base[0].exercises.map { it.name })
        assertEquals(100.0, base[0].exercises[0].sets.first().weight!!, 0.0)
        assertEquals(listOf(80.0), base[1].exercises.map { it.sets.first().weight })
    }

    @Test fun movingADayKeepsBothLinesOfALift() {
        val base = WorkoutParser.parse(backOff).toMutableList()
        WorkoutParser.move(null, "2026-09-07", null, "2026-09-09", base)
        assertEquals(1, base.size)
        assertEquals(listOf("squat", "bench", "squat"), base[0].exercises.map { it.name })
    }

    @Test fun aRefFindsItsLineAfterTheFileShifted() {
        val target = ref(WorkoutParser.parse(backOff), 2)
        val base = WorkoutParser.parse("2026-09-07 bench 60x8\n2026-09-07 squat 80x8 80x8\n")
        assertEquals(1, target.index(base[0].exercises))
    }

    @Test fun aRetriedDeleteThatAlreadyLandedTouchesNothing() {
        val base = WorkoutParser.parse(backOff).toMutableList()
        val delete = PendingWrite(Operation.Delete("squat"), "2026-09-07", "d", ref(base, 0))
        WorkoutParser.apply(delete, base)
        WorkoutParser.apply(delete, base)
        assertEquals("2026-09-07 bench 60x8\n2026-09-07 squat 80x8 80x8\n", WorkoutParser.serialize(base))
    }

    @Test fun aRetriedMoveThatAlreadyLandedMovesNothingElse() {
        val base = WorkoutParser.parse(backOff).toMutableList()
        val move = PendingWrite(Operation.Move("squat", "2026-09-08"), "2026-09-07", "m", ref(base, 0))
        WorkoutParser.apply(move, base)
        WorkoutParser.apply(move, base)
        assertEquals(listOf("bench", "squat"), base[0].exercises.map { it.name })
        assertEquals(listOf(100.0), base[1].exercises.map { it.sets.first().weight })
    }

    @Test fun aStaleRefAddsRatherThanOverwrites() {
        val base = WorkoutParser.parse("2026-09-07 squat 100x5\n").toMutableList()
        val gone = LineRef("2026-09-07", "squat", "2026-09-07 squat 80x8", 1)
        WorkoutParser.merge(entry("squat", w(80.0, 10)), "2026-09-07", gone, base)
        assertEquals(2, base[0].exercises.size)
    }

    @Test fun aQueuedWriteKeepsItsDayAsText() {
        val json = PendingCodec.encode(listOf(PendingWrite(Operation.Move(null, "2026-08-01"), "2026-08-02", "m")))
        assertTrue(json, json.contains("\"day\":\"2026-08-02\""))
        assertTrue(json, json.contains("\"toDay\":\"2026-08-01\""))
    }

    @Test fun aTargetedWriteRoundTrips() {
        val base = WorkoutParser.parse(backOff)
        val write = up(entry("squat", w(80.0, 10)), "2026-09-07", "e", ref(base, 2))
        val decoded = PendingCodec.decode(PendingCodec.encode(listOf(write)))!!.single()
        assertEquals(write, decoded)
        assertEquals(1, decoded.target?.occurrence)
    }

    @Test fun aQueueInSwiftsShapeDecodes() {
        // As iOS's JSONEncoder writes a PendingWrite.
        val swift = """[{"id":"6F1C1B9E-7A55-4D5E-9E35-2C0A4E2B7C10","operation":{"upsert":{"_0":{"id":"A","name":"bench","sets":[{"id":"B","weight":60,"reps":8}]}}},"day":"2026-08-02","message":"u"},
            {"id":"C","operation":{"delete":{"name":"row"}},"day":"2026-08-02","message":"d","cautious":true}]"""
        val q = PendingCodec.decode(swift)!!
        assertEquals("bench", q[0].exerciseName)
        assertEquals(60.0, (q[0].operation as Operation.Upsert).entry.sets[0].weight!!, 0.0)
        assertTrue(q[1].cautious)
        assertNull(PendingCodec.decode("not json"))
    }

    // ------------------------------------------------------------- import collisions

    private val logged get() = listOf(Session(d("2026-11-01"), listOf(entry("squat", w(100.0, 5)), entry("bench", w(70.0, 5)))))
    private val brought get() = listOf(
        Session(d("2026-11-01"), listOf(entry("squat", w(90.0, 5)), entry("bench", w(70.0, 5)))),
        Session(d("2026-11-02"), listOf(entry("deadlift", w(140.0, 3)))),
    )

    @Test fun collisionsAreTheDifferingLinesOfALiftAlreadyLogged() {
        val c = WorkoutParser.importCollisions(brought, logged)
        assertEquals(1, c.size)
        assertEquals("2026-11-01", c[0].day)
        assertEquals(100.0, c[0].existing.sets.first().weight!!, 0.0)
        assertEquals(90.0, c[0].incoming.sets.first().weight!!, 0.0)
    }

    @Test fun alongsideKeepsTheLoggedLineAndIsIdempotent() {
        val base = logged.toMutableList()
        val write = PendingWrite(Operation.ImportAlongside(brought), "2026-11-02", "Add")
        WorkoutParser.apply(write, base)
        val day = base.first { it.dateString == "2026-11-01" }
        assertEquals(listOf("squat", "bench", "squat"), day.exercises.map { it.name })
        assertEquals(listOf(100.0, 70.0, 90.0), day.exercises.map { it.sets.first().weight })
        val once = base.toList()
        WorkoutParser.apply(write, base)
        assertEquals(once, base)
    }

    @Test fun replacingStillReplaces() {
        val base = logged.toMutableList()
        WorkoutParser.apply(PendingWrite(Operation.Merge(brought), "2026-11-02", "Add"), base)
        assertEquals(listOf(90.0, 70.0), base.first { it.dateString == "2026-11-01" }.exercises.map { it.sets.first().weight })
    }

    // ------------------------------------------------------------- cautious (AuditFixTests)

    private fun log(t: String) = WorkoutParser.parse(t)
    private fun e(name: String, tokens: String) = WorkoutParser.parse("2026-11-20 $name $tokens").first().exercises.first()

    @Test fun anAssignedOldEditDoesNotLandOverANewerOne() {
        val old = log("2026-11-20 squat 100x5")
        val write = up(e("squat", "102.5x5"), "2026-11-20", "", LineRef.of(old[0].exercises[0], old[0])).copy(cautious = true)
        assertEquals(WorkoutParser.serialize(log("2026-11-20 squat 105x5")), WorkoutParser.serialize(WorkoutParser.applying(listOf(write), log("2026-11-20 squat 105x5"))))
        assertEquals(WorkoutParser.serialize(log("2026-11-20 squat 102.5x5")), WorkoutParser.serialize(WorkoutParser.applying(listOf(write), old)))
    }

    @Test fun anAssignedOldNewLineOnlyGoesWhereTheLiftIsntLogged() {
        val write = up(e("squat", "100x5"), "2026-11-20", "").copy(cautious = true)
        assertEquals(WorkoutParser.serialize(log("2026-11-20 squat 105x5")), WorkoutParser.serialize(WorkoutParser.applying(listOf(write), log("2026-11-20 squat 105x5"))))
        assertEquals(
            WorkoutParser.serialize(log("2026-11-20 bench 70x5\n2026-11-20 squat 100x5")),
            WorkoutParser.serialize(WorkoutParser.applying(listOf(write), log("2026-11-20 bench 70x5"))),
        )
    }

    @Test fun anAssignedOldDeleteNeedsItsExactLine() {
        val old = log("2026-11-20 squat 100x5")
        val write = PendingWrite(Operation.Delete("squat"), "2026-11-20", "", LineRef.of(old[0].exercises[0], old[0]), cautious = true)
        assertEquals(1, WorkoutParser.applying(listOf(write), log("2026-11-20 squat 105x5")).size)
        assertTrue(WorkoutParser.applying(listOf(write), old).isEmpty())
        val byName = PendingWrite(Operation.Delete("squat"), "2026-11-20", "", cautious = true)
        assertEquals(1, WorkoutParser.applying(listOf(byName), old).size)
    }

    @Test fun cautiousRoundTrips() {
        val plain = up(e("squat", "100x5"), "2026-11-20", "m")
        assertFalse(PendingCodec.decode(PendingCodec.encode(listOf(plain)))!![0].cautious)
        assertTrue(PendingCodec.decode(PendingCodec.encode(listOf(plain.copy(cautious = true))))!![0].cautious)
    }
}
