import Foundation

/// Which logged lifts the pickers lead with. The log keeps every lift for
/// ever; the picker needn't. A lift not done in eight weeks moves down to
/// "not done lately", and one the lifter hid leaves the list until it is
/// logged again — the log itself is never touched.
struct LiftShelf: Equatable, RawRepresentable {
    /// Lowercased name → the day it was hidden.
    var hidden: [String: String]

    init(hidden: [String: String] = [:]) { self.hidden = hidden }

    /// "barbell-row@2026-11-29,upright-row@2026-11-29"
    init?(rawValue: String) {
        var hidden: [String: String] = [:]
        for pair in rawValue.split(separator: ",") {
            let parts = pair.split(separator: "@")
            guard parts.count == 2 else { continue }
            hidden[String(parts[0]).lowercased()] = String(parts[1])
        }
        self.hidden = hidden
    }

    var rawValue: String {
        hidden.keys.sorted().map { "\($0)@\(hidden[$0] ?? "")" }.joined(separator: ",")
    }

    /// Eight weeks: a programme cycles through its lifts well inside that.
    static let lately: TimeInterval = 56 * 86_400

    mutating func hide(_ name: String, today: Date = Date()) {
        hidden[name.lowercased()] = Session.dateFormatter.string(from: today)
    }

    /// Hidden, and not logged since it was. Dates are yyyy-MM-dd, so they
    /// compare as strings. The log only knows days: a lift logged on the day
    /// it was hidden counts as logged again, so one done today can't be
    /// hidden (the picker doesn't offer it).
    func isHidden(_ name: String, lastDone: Date?) -> Bool {
        guard let day = hidden[name.lowercased()] else { return false }
        guard let lastDone else { return true }
        return Session.dateFormatter.string(from: lastDone) < day
    }

    /// Whether a lift last done on this day can be hidden today.
    static func canHide(lastDone: Date?, today: Date = Date()) -> Bool {
        guard let lastDone else { return true }
        return Session.dateFormatter.string(from: lastDone) < Session.dateFormatter.string(from: today)
    }

    /// The names split for the picker, each half in the order given: lifts
    /// done in the last eight weeks (or with no date known), then older
    /// ones. Hidden lifts are in neither.
    func sort(_ names: [String], lastDone: [String: Date], today: Date = Date()) -> (recent: [String], older: [String]) {
        var recent: [String] = []
        var older: [String] = []
        for name in names {
            let last = lastDone[name.lowercased()]
            if isHidden(name, lastDone: last) { continue }
            if let last, today.timeIntervalSince(last) > Self.lately { older.append(name) } else { recent.append(name) }
        }
        return (recent, older)
    }

    /// The last day each lift was logged, keyed by lowercased name.
    static func lastDone(in sessions: [Session]) -> [String: Date] {
        var last: [String: Date] = [:]
        for session in sessions {
            for ex in session.exercises {
                let key = ex.name.lowercased()
                if (last[key] ?? .distantPast) < session.date { last[key] = session.date }
            }
        }
        return last
    }
}
