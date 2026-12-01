import XCTest
@testable import LiftLogCore

/// History brought in through the coach meets days already logged: the
/// lifter chooses between replacing those lines and keeping both.
final class ImportCollisionTests: XCTestCase {

    private func date(_ s: String) -> Date { Session.dateFormatter.date(from: s)! }
    private func entry(_ name: String, _ weight: Double, _ reps: Int) -> ExerciseEntry {
        ExerciseEntry(name: name, sets: [WorkSet(weight: weight, added: nil, reps: reps)])
    }

    private var logged: [Session] {
        [Session(date: date("2026-11-01"), exercises: [entry("squat", 100, 5), entry("bench", 70, 5)])]
    }

    private var brought: [Session] {
        [Session(date: date("2026-11-01"), exercises: [entry("squat", 90, 5), entry("bench", 70, 5)]),
         Session(date: date("2026-11-02"), exercises: [entry("deadlift", 140, 3)])]
    }

    func testCollisionsAreTheDifferingLinesOfALiftAlreadyLogged() {
        let c = WorkoutParser.importCollisions(brought, with: logged)
        XCTAssertEqual(c.count, 1, "bench is the same line either way; deadlift's day is empty")
        XCTAssertEqual(c.first?.day, "2026-11-01")
        XCTAssertEqual(c.first?.existing.sets.first?.weight, 100)
        XCTAssertEqual(c.first?.incoming.sets.first?.weight, 90)
    }

    func testAlongsideKeepsTheLoggedLine() {
        var base = logged
        WorkoutParser.apply(PendingWrite(operation: .importAlongside(sessions: brought), date: date("2026-11-02"), message: "Add"), to: &base)
        let day = base.first { $0.dateString == "2026-11-01" }!
        XCTAssertEqual(day.exercises.map(\.name), ["squat", "bench", "squat"], "the logged squat stays; the identical bench isn't doubled")
        XCTAssertEqual(day.exercises.compactMap(\.sets.first?.weight), [100, 70, 90])
        XCTAssertEqual(base.map(\.dateString), ["2026-11-01", "2026-11-02"])
    }

    func testAlongsideIsIdempotentOnRetry() {
        var base = logged
        let write = PendingWrite(operation: .importAlongside(sessions: brought), date: date("2026-11-02"), message: "Add")
        WorkoutParser.apply(write, to: &base)
        let once = base
        WorkoutParser.apply(write, to: &base)
        XCTAssertEqual(base, once, "a queued import replayed after it landed adds nothing")
    }

    func testReplacingStillReplaces() {
        var base = logged
        WorkoutParser.apply(PendingWrite(operation: .merge(sessions: brought), date: date("2026-11-02"), message: "Add"), to: &base)
        let day = base.first { $0.dateString == "2026-11-01" }!
        XCTAssertEqual(day.exercises.compactMap(\.sets.first?.weight), [90, 70])
    }

    func testAlongsideRoundTripsThroughTheQueue() throws {
        let original = [PendingWrite(operation: .importAlongside(sessions: brought), date: date("2026-11-02"), message: "Add 2 sessions")]
        let decoded = try JSONDecoder().decode([PendingWrite].self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.first?.exerciseName, "2 sessions")
    }
}
