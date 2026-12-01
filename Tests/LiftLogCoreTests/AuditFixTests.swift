import XCTest
@testable import LiftLogCore

/// Regressions from the pre-release audit: old writes assigned by hand never
/// land over newer changes, and a destination reads back from its key.
final class AuditFixTests: XCTestCase {
    private func day(_ s: String) -> Date { Session.dateFormatter.date(from: s)! }
    private func entry(_ name: String, _ tokens: String) -> ExerciseEntry {
        WorkoutParser.parse("2026-11-20 \(name) \(tokens)").first!.exercises.first!
    }
    private func log(_ text: String) -> [Session] { WorkoutParser.parse(text) }

    func testAnAssignedOldEditDoesNotLandOverANewerOne() {
        // Queued offline before the update: 100x5 → 102.5x5 on the 20th.
        let old = log("2026-11-20 squat 100x5")
        let ref = LineRef(old[0].exercises[0], in: old[0])
        var write = PendingWrite(entry: entry("squat", "102.5x5"), date: day("2026-11-20"), message: "", replacing: ref)
        write.cautious = true
        // Since then the day was corrected to 105x5 and pushed.
        XCTAssertEqual(WorkoutParser.serialize(WorkoutParser.applying([write], to: log("2026-11-20 squat 105x5"))),
                       WorkoutParser.serialize(log("2026-11-20 squat 105x5")))
        // Unchanged since: the old edit still lands.
        XCTAssertEqual(WorkoutParser.serialize(WorkoutParser.applying([write], to: old)),
                       WorkoutParser.serialize(log("2026-11-20 squat 102.5x5")))
    }

    func testAnAssignedOldNewLineOnlyGoesWhereTheLiftIsntLogged() {
        var write = PendingWrite(entry: entry("squat", "100x5"), date: day("2026-11-20"), message: "")
        write.cautious = true
        XCTAssertEqual(WorkoutParser.serialize(WorkoutParser.applying([write], to: log("2026-11-20 squat 105x5"))),
                       WorkoutParser.serialize(log("2026-11-20 squat 105x5")))
        XCTAssertEqual(WorkoutParser.serialize(WorkoutParser.applying([write], to: log("2026-11-20 bench 70x5"))),
                       WorkoutParser.serialize(log("2026-11-20 bench 70x5\n2026-11-20 squat 100x5")))
    }

    func testAnAssignedOldDeleteNeedsItsExactLine() {
        let old = log("2026-11-20 squat 100x5")
        var write = PendingWrite(operation: .delete(name: "squat"), date: day("2026-11-20"), message: "",
                                 target: LineRef(old[0].exercises[0], in: old[0]))
        write.cautious = true
        XCTAssertEqual(WorkoutParser.applying([write], to: log("2026-11-20 squat 105x5")).count, 1)
        XCTAssertTrue(WorkoutParser.applying([write], to: old).isEmpty)
        // Name-only, from before lines were pinned: never applied cautiously.
        var byName = PendingWrite(operation: .delete(name: "squat"), date: day("2026-11-20"), message: "")
        byName.cautious = true
        XCTAssertEqual(WorkoutParser.applying([byName], to: old).count, 1)
    }

    func testCautiousRoundTripsAndOldQueuesReadAsNotCautious() throws {
        var write = PendingWrite(entry: entry("squat", "100x5"), date: day("2026-11-20"), message: "m")
        let plain = try JSONDecoder().decode(PendingWrite.self, from: JSONEncoder().encode(write))
        XCTAssertFalse(plain.cautious)
        write.cautious = true
        XCTAssertTrue(try JSONDecoder().decode(PendingWrite.self, from: JSONEncoder().encode(write)).cautious)
    }

    func testADestinationReadsBackFromItsKey() {
        let gh = FileDestination.github(owner: "Me", repo: "lifts|log", branch: "main", path: "logs/100%.md")
        for kind in FileDestination.Kind.allCases {
            let parsed = FileDestination.parse(key: gh.key(kind))
            XCTAssertEqual(parsed?.destination.key(kind), gh.key(kind))
            XCTAssertEqual(parsed?.kind, kind)
        }
        let ic = FileDestination.icloud(path: "training.md")
        XCTAssertEqual(FileDestination.parse(key: ic.key(.outbox))?.destination.key(.outbox), ic.key(.outbox))
        XCTAssertNil(FileDestination.parse(key: "gh_pending"))
        XCTAssertNil(FileDestination.parse(key: "session_draft"))
    }
}
