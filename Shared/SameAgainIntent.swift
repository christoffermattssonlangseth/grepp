import AppIntents

/// The one button on the lock screen: land the next set without unlocking.
/// The Last session widget has it too, as "+ squat 100x5".
///
/// A Live Activity intent runs in the *app's* process — the system wakes the
/// app in the background to perform it — so the extension only has to name
/// it, and the app decides what it does. The app installs `handler` at launch;
/// in the extension it stays nil, and the extension never performs it anyway.
nonisolated struct SameAgainIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Same again"
    static var description = IntentDescription(
        "Lands the next planned set, or repeats the last one, and restarts the rest clock.")
    static var openAppWhenRun = false
    static var isDiscoverable = false
    /// Runs from the lock screen without unlocking: the default policy wants
    /// authentication, which on a locked phone turns the tap into nothing.
    /// Landing one more set of the lift you're already doing is fine unlocked.
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    /// Async, and awaited: when the phone is locked the system launches the
    /// app just to run this and may suspend it the moment `perform` returns,
    /// so the lock-screen update and the notification must be done by then.
    @MainActor static var handler: ((_ fromWidget: Bool, _ shown: Shown?) async -> Void)?

    /// What the widget's button showed when it was drawn, handed back with
    /// the tap so the app lands that set or none: a widget can be drawn from
    /// a snapshot older than the draft.
    struct Shown: Sendable, Equatable {
        var lift: String
        /// `yyyy-MM-dd`, the day the set was loaded for.
        var day: String
        /// The set as the button spelled it: `100x5`.
        var set: String
    }

    /// Pressed on the widget rather than the rest timer. The timer's button
    /// ends a rest left running for half an hour instead of landing a set; on
    /// the widget, which names the set it lands, a press always lands it.
    @Parameter(title: "From widget") var fromWidget: Bool
    @Parameter(title: "Lift") var lift: String?
    @Parameter(title: "Day") var day: String?
    @Parameter(title: "Set") var set: String?

    init() { fromWidget = false }
    init(fromWidget: Bool) { self.fromWidget = fromWidget }
    /// The widget's button, naming what it shows.
    init(shown: Shown) {
        fromWidget = true
        lift = shown.lift
        day = shown.day
        set = shown.set
    }

    func perform() async throws -> some IntentResult {
        let shown = lift.flatMap { lift in day.flatMap { day in set.map { Shown(lift: lift, day: day, set: $0) } } }
        if let handler = await Self.handler { await handler(fromWidget, shown) }
        return .result()
    }
}
