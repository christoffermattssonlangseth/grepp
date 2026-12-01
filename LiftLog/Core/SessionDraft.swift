import Foundation

/// The exercise being logged right now, so a backgrounded-and-killed app costs
/// nothing: the sets already landed, what's in the fields, the plan and queue
/// Coach handed over, and when the rest clock started.
struct SessionDraft: Codable, Equatable {
    /// Saved as its day, so a kill and a flight don't move the lift.
    @DayCoded var date: Date
    var name: String
    var sets: [WorkSet]
    var isBodyweight: Bool
    var weightText: String
    var addedText: String
    var repsText: String
    var plan: [WorkSet]?
    var queue: [ExerciseEntry]
    var restStart: Date?
    /// The day was picked on purpose, so a backfill restored after a kill
    /// doesn't ask about its day again. Nil in drafts saved before it was kept.
    var dateChosen: Bool? = nil
    /// The logged line the lift was opened from, which finishing replaces.
    var target: LineRef? = nil
    /// A set BarVelo measured that hasn't been landed yet, so a kill between
    /// the handoff and the tap doesn't lose it. Nil in older drafts.
    var measured: VelocitySet? = nil
    /// Measurements riding on landed sets, by the set's id, until Finish
    /// writes them to velocity.md. Nil in older drafts.
    var measurements: [UUID: VelocitySet]? = nil
    /// How many sets were landed when BarVelo was opened to measure, so a
    /// set landed before the speeds came back can be offered them. Nil when
    /// BarVelo wasn't opened from here, and in older drafts.
    var setsWhenMeasureOpened: Int? = nil
    /// The landed set the held measurement is offered to ("attach to set N"),
    /// by id, so a kill while the question is up doesn't land the speeds on
    /// the next set instead. Nil when there is no offer, and in older drafts.
    var attachOffer: UUID? = nil
    /// BarVelo counted other reps than were typed: the note shown over the
    /// held measurement, with its "use N". Nil without, and in older drafts.
    var repsNote: String? = nil

    /// Nothing worth keeping: no lift chosen, nothing landed, nothing queued,
    /// no speeds held. Numbers typed but not yet added don't count on their own.
    var isEmpty: Bool { name.isEmpty && sets.isEmpty && queue.isEmpty && measured == nil }

    /// The set the plan says comes next, if the plan has one left.
    var nextPlanned: WorkSet? {
        guard let plan, sets.count < plan.count else { return nil }
        return plan[sets.count]
    }

    /// What "same again" lands: the next planned set, else the last one landed.
    /// Nil when nothing has been landed and nothing is planned.
    var sameAgainSet: WorkSet? {
        nextPlanned ?? sets.last
    }
}

extension SessionDraft {
    /// A tap on the widget's add-set button names what the button showed:
    /// the lift, the day and the set. It lands only when the draft would
    /// land exactly that, today — a widget left showing an earlier state
    /// (another lift loaded since, the plan moved on, the day changed, a
    /// backfill opened) must not add a set nobody saw.
    func matchesWidgetTap(lift: String, day: String, set: String, now: Date = Date()) -> Bool {
        guard !name.isEmpty, name == lift, let next = sameAgainSet, next.token == set else { return false }
        let drafted = Session.dateFormatter.string(from: date)
        return drafted == day && Session.dateFormatter.string(from: now) == day
    }
}
