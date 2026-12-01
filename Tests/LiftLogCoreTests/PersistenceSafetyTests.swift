import XCTest
@testable import LiftLogCore

/// A BarVelo handoff can't carry a number that won't save, and a value that
/// won't encode never costs the one saved before it.
final class PersistenceSafetyTests: XCTestCase {

    private func url(_ s: String) -> URL { URL(string: s)! }
    private let good = "grepp://velocity?lift=squat&load=100&mcv=0.52,0.50&peak=0.71,0.66&rom=0.68,0.70&date=2026-11-05"

    // MARK: - Intake

    func testNonFinitePeakOrRangeOfMotionIsRefused() {
        XCTAssertNotNil(VelocitySet(url: url(good)))
        for bad in ["peak=nan,0.66", "peak=inf,0.66", "peak=-infinity", "rom=nan", "rom=0.68,inf", "rom=Infinity"] {
            let key = String(bad.prefix { $0 != "=" })
            let link = good.replacingOccurrences(of: key == "peak" ? "peak=0.71,0.66" : "rom=0.68,0.70", with: bad)
            XCTAssertNil(VelocitySet(url: url(link)), bad)
        }
    }

    func testNonFiniteSpeedIsRefused() {
        XCTAssertNil(VelocitySet(url: url(good.replacingOccurrences(of: "mcv=0.52,0.50", with: "mcv=0.52,nan"))))
    }

    func testOutOfRangeAndOversizedMeasurementsAreRefused() {
        XCTAssertNil(VelocitySet(url: url(good.replacingOccurrences(of: "rom=0.68,0.70", with: "rom=-0.1"))))
        XCTAssertNil(VelocitySet(url: url(good.replacingOccurrences(of: "peak=0.71,0.66", with: "peak=50"))))
        let many = Array(repeating: "0.5", count: VelocitySet.maxReps + 1).joined(separator: ",")
        XCTAssertNil(VelocitySet(url: url(good.replacingOccurrences(of: "mcv=0.52,0.50", with: "mcv=\(many)"))))
    }

    func testAnAcceptedHandoffAlwaysEncodes() throws {
        let v = try XCTUnwrap(VelocitySet(url: url(good)))
        XCTAssertNoThrow(try JSONEncoder().encode(v))
        var box = VelocityOutbox()
        box.add([v])
        XCTAssertNoThrow(try JSONEncoder().encode(box))
    }

    // MARK: - Saving

    private struct Holds: Codable, Equatable { var x: Double }

    private func defaults() -> UserDefaults {
        let name = "PersistenceSafetyTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testAFailedEncodeKeepsTheLastSavedValue() {
        let d = defaults()
        XCTAssertTrue(SafeDefaults.store(Holds(x: 1), forKey: "k", in: d))
        XCTAssertFalse(SafeDefaults.store(Holds(x: .nan), forKey: "k", in: d), "NaN doesn't encode as JSON")
        XCTAssertEqual(SafeDefaults.load(Holds.self, forKey: "k", in: d), Holds(x: 1), "the queue that was there is still there")
    }

    func testAFailedEncodeOfAQueueKeepsTheWholeQueue() throws {
        let d = defaults()
        var box = VelocityOutbox()
        box.add([try XCTUnwrap(VelocitySet(url: url(good)))])
        XCTAssertTrue(SafeDefaults.store(box, forKey: "outbox", in: d))
        // A set that slipped past intake with a NaN somewhere.
        var poisoned = try XCTUnwrap(VelocitySet(url: url(good)))
        poisoned.peak = [.nan]
        poisoned.lift = "bench"
        var grown = box
        grown.add([poisoned])
        XCTAssertFalse(SafeDefaults.store(grown, forKey: "outbox", in: d))
        XCTAssertEqual(SafeDefaults.load(VelocityOutbox.self, forKey: "outbox", in: d)?.count, 1)
    }

    func testNilClearsOnPurpose() {
        let d = defaults()
        SafeDefaults.store(Holds(x: 1), forKey: "k", in: d)
        XCTAssertTrue(SafeDefaults.store(Holds?.none, forKey: "k", in: d))
        XCTAssertNil(d.object(forKey: "k"))
    }
}
