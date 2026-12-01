import XCTest
@testable import LiftLogCore

/// The widget's add-set button lands what it showed, or nothing.
final class WidgetTapTests: XCTestCase {

    private let today = Session.dateFormatter.date(from: "2026-11-29")!
    private var day: String { Session.dateFormatter.string(from: today) }

    private func draft(name: String = "squat", date: Date? = nil,
                       sets: [WorkSet] = [WorkSet(weight: 100, added: nil, reps: 5)],
                       plan: [WorkSet]? = nil) -> SessionDraft {
        SessionDraft(date: date ?? today, name: name, sets: sets, isBodyweight: false,
                     weightText: "", addedText: "", repsText: "", plan: plan, queue: [], restStart: nil)
    }

    func testTheSetShownLands() {
        XCTAssertTrue(draft().matchesWidgetTap(lift: "squat", day: day, set: "100x5", now: today.addingTimeInterval(3600)))
    }

    func testAnotherLiftLoadedSinceDoesNot() {
        XCTAssertFalse(draft(name: "deadlift").matchesWidgetTap(lift: "squat", day: day, set: "100x5", now: today))
    }

    func testThePlanMovingOnDoesNot() {
        let plan = [WorkSet(weight: 100, added: nil, reps: 5), WorkSet(weight: 90, added: nil, reps: 8)]
        // One planned set landed: "same again" would now land 90x8, not the 100x5 shown.
        XCTAssertFalse(draft(plan: plan).matchesWidgetTap(lift: "squat", day: day, set: "100x5", now: today))
        XCTAssertTrue(draft(plan: plan).matchesWidgetTap(lift: "squat", day: day, set: "90x8", now: today))
    }

    func testADraftForAnotherDayDoesNot() {
        let yesterday = Session.dateFormatter.date(from: "2026-11-28")!
        XCTAssertFalse(draft(date: yesterday).matchesWidgetTap(lift: "squat", day: day, set: "100x5", now: today),
                       "a backfill opened since must not take the tap")
    }

    func testAButtonFromYesterdayDoesNotLandToday() {
        let tomorrow = Session.dateFormatter.date(from: "2026-11-30")!.addingTimeInterval(3600)
        XCTAssertFalse(draft().matchesWidgetTap(lift: "squat", day: day, set: "100x5", now: tomorrow))
    }

    func testNothingToLandOrNothingShownDoesNot() {
        XCTAssertFalse(draft(sets: []).matchesWidgetTap(lift: "squat", day: day, set: "100x5", now: today))
        XCTAssertFalse(draft(name: "").matchesWidgetTap(lift: "", day: day, set: "100x5", now: today))
        XCTAssertFalse(draft().matchesWidgetTap(lift: "squat", day: "", set: "100x5", now: today))
    }
}
