import SwiftUI

/// Live session logger: shows the lifts already logged for the selected day,
/// plus an input area to build up one lift's sets and "finish" it — which
/// saves it beside the rest of the log and resets the input for the next.
///
/// Bold / gym-friendly styling: big touch targets, a strong accent, chunky
/// buttons and oversized number fields you can hit mid-set.
struct LogView: View {
    @EnvironmentObject var store: Store

    @State private var date = Date()
    /// The date was picked on purpose — the pill, or a lift opened from
    /// History — rather than inherited from a stale view or an old draft. Only
    /// a deliberate date skips the wrong-day check at finish.
    @State private var dateChosen = false
    /// What was about to happen on a day that isn't today and wasn't chosen —
    /// the first set of a lift, or finishing it — held while the dialog asks.
    private enum DayCheck: Identifiable {
        case set(WorkSet), finish
        var id: String { if case .finish = self { return "finish" } else { return "set" } }
    }
    @State private var dayCheck: DayCheck?
    /// The logged line the lift in the fields came from — opened from
    /// History or the day's card, or picked when already logged. Finishing
    /// replaces that line and no other: a day can have the lift twice.
    @State private var editing: LineRef?
    /// Something wants the input area — a prescription, a lift opened to edit
    /// — while sets are landed in it. Held until the lifter says which wins.
    private enum Replace: Identifiable {
        case prescription, edit(ExerciseEntry, Date, LineRef?), pick(String)
        var id: String {
            switch self {
            case .prescription: "rx"
            case .edit(let ex, _, _): "edit-\(ex.name)"
            case .pick(let name): "pick-\(name)"
            }
        }
    }
    @State private var pendingReplace: Replace?
    /// Another lift picked while sets are landed: asked about once the
    /// picker has gone, since a dialog can't rise over a closing sheet.
    @State private var heldPick: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var name = ""
    @State private var sets: [WorkSet] = []
    /// The calendar under the date pill is open.
    @State private var pickingDate = false
    /// The session clock's start time, and its reset, on a tap of the pill.
    @State private var showingClock = false
    /// The rest target's wheel is open.
    @State private var pickingRest = false

    @State private var isBodyweight = false
    @State private var weightText = ""
    @State private var addedText = ""
    @State private var repsText = ""
    /// The set BarVelo just measured, shown over the fields until it's landed.
    @State private var measured: VelocitySet?
    /// BarVelo counted a different number of reps than were typed or planned.
    @State private var repsNote: String?
    /// Measurements landed, by the id of the set they were landed as, waiting
    /// for Finish to number them and send them to velocity.md. A set removed
    /// takes its measurement with it; a lift discarded takes them all, since
    /// speeds for a set never logged have nothing to name.
    @State private var measurements: [UUID: VelocitySet] = [:]
    /// Sets landed when BarVelo was opened from here; nil when it wasn't.
    @State private var setsWhenMeasureOpened: Int?
    /// The set landed before the held measurement came back, offered it:
    /// "attach to set N".
    @State private var attachOffer: UUID?

    @State private var showingPicker = false
    /// The lift card the picker grows out of, and shrinks back into.
    @Namespace private var pickerZoom
    /// The sets Coach prescribed, shown as a target and used to prefill each next set.
    @State private var plan: [WorkSet]?
    /// Exercises still to come after this one, when Coach handed over a session.
    @State private var queue: [ExerciseEntry] = []
    /// How long to rest before the timer says you're due. Persisted: it's a habit.
    @AppStorage(Prefs.restTarget) private var restTarget = 90
    /// The bar and the plates the calculator has to work with. Set in Settings.
    @AppStorage(Prefs.barWeight) private var barWeight: Double = 20
    @AppStorage(Prefs.plateInventory) private var inventory = PlateInventory.standard
    /// Exercises on a bar other than the default — seal rows on the 10, say.
    @AppStorage(Prefs.barOverrides) private var barOverrides = BarOverrides()

    /// The bar for the exercise in the field: its own if it has one, else the default.
    private var effectiveBar: Double { barOverrides.bar(for: name) ?? barWeight }
    /// Haptic triggers — bumped on the event, never read.
    /// Set once the saved draft has been looked at, so a view rebuild can't
    /// restore over the top of live work.
    @State private var restored = false
    @State private var setAdded = 0
    /// The set that just landed, lit orange for a moment.
    @State private var flashedSet: UUID?
    @State private var exerciseFinished = 0
    @State private var recordSet = 0
    @StateObject private var strava = StravaService.shared
    @AppStorage(Prefs.stravaEnabled) private var stravaEnabled = true
    @State private var stravaStatus: String?
    @State private var stravaError: String?
    /// When non-nil, the rest clock is running from this instant.
    @State private var restStart: Date?
    @State private var isSpinning = false
    @FocusState private var focus: Field?
    private enum Field { case weight, reps }

    /// The big numbers follow Dynamic Type: sized to read at a glance
    /// mid-set, and larger for whoever has asked for larger. The field and
    /// its font are capped where two of them would no longer fit side by side.
    @ScaledMetric(relativeTo: .title2) private var liftNameSize: CGFloat = 22
    @ScaledMetric(relativeTo: .largeTitle) private var restClockSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var fieldNumberSize: CGFloat = 40
    @ScaledMetric(relativeTo: .largeTitle) private var fieldHeight: CGFloat = Theme.bigFieldHeight

    /// The selected day's session, if anything is logged on it.
    private var todaySession: Session? {
        let key = Session.dateFormatter.string(from: date)
        return store.sessions.first { $0.dateString == key }
    }

    /// Exercises already saved for the selected day.
    private var todayExercises: [ExerciseEntry] { todaySession?.exercises ?? [] }

    /// The lift as already logged on the day in hand, under any spelling.
    private func loggedToday(_ lift: String) -> ExerciseEntry? {
        todayExercises.first { Analytics.matches($0.name, lift) }
    }

    /// The line `ex` is on the day in hand.
    private func lineRef(_ ex: ExerciseEntry?) -> LineRef? {
        guard let ex, let session = todaySession else { return nil }
        return LineRef(ex, in: session)
    }

    private var lastEntry: ExerciseEntry? {
        name.isEmpty ? nil : store.lastEntry(for: name, before: date)
    }

    private var parsedWeight: Double? { Double(weightText.replacingOccurrences(of: ",", with: ".")) }
    private var parsedAdded: Double? { Double(addedText.replacingOccurrences(of: ",", with: ".")) }
    private var parsedReps: Int? { Int(repsText) }
    private var canAddSet: Bool { parsedReps != nil && (isBodyweight || parsedWeight != nil) }
    private var canFinish: Bool { !name.isEmpty && !sets.isEmpty && !store.isBusy }
    private var isToday: Bool { Calendar.current.isDateInToday(date) }
    /// "Tue 9 Sep" — the day in the pill, for the banner and the dialog.
    private var dayLabel: String { date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
    /// "sun 18 oct" for the pill: lowercase like the app's labels, the same
    /// shape as History's day headers.
    private var pillLabel: String {
        date.formatted(Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
            .locale(Locale(identifier: "en_GB"))).replacingOccurrences(of: ",", with: "").lowercased()
    }
    /// The catch: a day that isn't today, wasn't picked, and isn't a session
    /// that ran past midnight is probably a mistake. Ask before it's a line.
    private var needsDayCheck: Bool {
        DayGuard.needsCheck(date: date, chosen: dateChosen, sessionStart: store.sessionStart(on: date))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    logHeader
                    dayRow
                    if !todayExercises.isEmpty { todaySessionCard }
                    if store.sessions.isEmpty && !store.isBusy { emptyLogCard }
                    if !isToday { dayBanner }
                    sectionLabel("add lift")
                    exerciseCard
                    addSetCard
                    if !sets.isEmpty { setsCard }
                    finishButton
                    if !queue.isEmpty { upNext }
                    if !store.status.isEmpty {
                        Text(store.status).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
            .dismissesKeyboardOnTap()
            // The rest clock is pinned, not scrolled: between sets it's the one
            // thing on the screen you look at, and it must never be a swipe away.
            .safeAreaInset(edge: .bottom) {
                if restStart != nil {
                    restTimerCard
                        .padding(.horizontal, 18)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: restStart != nil)
            .background(Theme.backgroundView)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingPicker, onDismiss: {
                if let picked = heldPick { heldPick = nil; pendingReplace = .pick(picked) }
            }) {
                ExercisePickerView(history: store.knownExercises) { picked in
                    if !sets.isEmpty, picked.caseInsensitiveCompare(name) != .orderedSame {
                        heldPick = picked
                    } else {
                        switchLift(to: picked)
                    }
                }
                .navigationTransition(.zoom(sourceID: "lift", in: pickerZoom))
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focus = nil }
                }
            }
            // 11. Feel: a tap that lands a set should be felt, and finishing more so.
            .sensoryFeedback(.impact(flexibility: .rigid, intensity: 1), trigger: setAdded)
            .sensoryFeedback(.success, trigger: exerciseFinished)
            // A record lands on top of the ordinary set buzz: a heavy hit after a
            // medium one, which reads as "more" without a second haptic vocabulary.
            .sensoryFeedback(.impact(weight: .heavy, intensity: 1), trigger: recordSet)
            .refreshable { await store.load() }
            // A handoff that arrived before this screen existed (BarVelo
            // opening a cold app) is taken once the draft is back.
            .onAppear { restoreDraft(); applyVelocity(); refreshDay(); applyEditRequest(); applyPrescription() }
            .confirmationDialog(
                "Discard \(sets.count) landed \(sets.count == 1 ? "set" : "sets") of \(Theme.readableName(name))?",
                isPresented: Binding(get: { pendingReplace != nil }, set: { if !$0 { pendingReplace = nil } }),
                titleVisibility: .visible, presenting: pendingReplace
            ) { replace in
                Button("Discard and continue", role: .destructive) { resume(replace) }
                Button("Keep them", role: .cancel) {
                    if case .prescription = replace { store.prescriptionRequest = [] }
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refreshDay() } }
            .confirmationDialog(
                "Logging \(Theme.readableName(name)) on \(dayLabel) — that isn't today.",
                isPresented: Binding(get: { dayCheck != nil }, set: { if !$0 { dayCheck = nil } }),
                titleVisibility: .visible, presenting: dayCheck
            ) { check in
                Button("Log on today instead") {
                    date = Date()
                    dateChosen = true
                    resume(check)
                }
                Button("Keep \(dayLabel)") {
                    dateChosen = true
                    resume(check)
                }
                Button("Cancel", role: .cancel) {}
            }
            // Everything in flight, saved on every change — one equatable value,
            // so it's one modifier rather than one per field.
            .onChange(of: currentDraft) { _, draft in store.saveDraft(draft) }
            .onChange(of: restStart) { _, _ in syncRest() }
            .onChange(of: restTarget) { _, _ in syncRest() }
            .onChange(of: store.draftRevision) { _, _ in takeInOutsideDraft() }
            .onChange(of: store.editRequest) { _, _ in applyEditRequest() }
            .onChange(of: store.prescriptionRequest) { _, _ in applyPrescription() }
            .onChange(of: store.velocityRequest) { _, _ in applyVelocity() }
            // By id: three 100×5s read the same, but only one was filmed.
            .onChange(of: sets.map(\.id)) { _, ids in
                let kept = measurements.filter { ids.contains($0.key) }
                if kept.count != measurements.count { measurements = kept }
            }
        }
    }

    /// What's in flight, or nil when nothing is worth keeping.
    private var currentDraft: SessionDraft? {
        let draft = SessionDraft(date: date, name: name, sets: sets, isBodyweight: isBodyweight,
                                 weightText: weightText, addedText: addedText, repsText: repsText,
                                 plan: plan, queue: queue, restStart: restStart,
                                 dateChosen: dateChosen, target: editing,
                                 measured: measured, measurements: measurements.isEmpty ? nil : measurements,
                                 setsWhenMeasureOpened: setsWhenMeasureOpened,
                                 attachOffer: attachOffer, repsNote: repsNote)
        return draft.isEmpty ? nil : draft
    }

    /// Pick up where a killed app left off. Only into an empty input area, and
    /// only once per view lifetime. A rest clock older than half an hour is
    /// dropped — that isn't a rest any more.
    private func restoreDraft() {
        guard !restored else { return }
        restored = true
        guard let d = store.draft, name.isEmpty, sets.isEmpty, queue.isEmpty else { return }
        date = d.date
        // A backfill on a chosen day stays chosen: no second "that isn't today".
        dateChosen = d.dateChosen ?? false
        editing = d.target
        name = d.name
        sets = d.sets
        isBodyweight = d.isBodyweight
        weightText = d.weightText; addedText = d.addedText; repsText = d.repsText
        plan = d.plan
        queue = d.queue
        measured = d.measured
        measurements = d.measurements ?? [:]
        setsWhenMeasureOpened = d.setsWhenMeasureOpened
        // The question that was up when the app was killed is up again.
        attachOffer = d.attachOffer
        repsNote = d.repsNote
        if let start = d.restStart, Date().timeIntervalSince(start) < 30 * 60 { restStart = start }
        // Whether or not a rest came back, the lock screen must agree: this is
        // what clears a Live Activity left over from a session that just stopped.
        syncRest()
    }

    /// A set landed from the lock screen: the draft moved without this screen
    /// knowing. Take it back in whole, then line up the next set as `land` would.
    private func takeInOutsideDraft() {
        guard let d = store.draft else { return }
        let grew = d.sets.count > sets.count
        date = d.date
        dateChosen = d.dateChosen ?? dateChosen
        editing = d.target
        name = d.name
        sets = d.sets
        isBodyweight = d.isBodyweight
        plan = d.plan
        queue = d.queue
        restStart = d.restStart
        // The lock screen's set may have taken the held speeds (Store.sameAgain).
        measured = d.measured
        measurements = d.measurements ?? [:]
        attachOffer = d.attachOffer
        repsNote = d.repsNote
        if measured == nil { repsNote = nil; attachOffer = nil }
        if grew {
            if record(at: sets.count - 1) != nil { recordSet += 1 }
            setAdded += 1
            if let plan, sets.count < plan.count { prefill(plan[sets.count]) }
        }
    }

    /// Load a prescription from Coach. The first set's numbers go in the fields
    /// and the whole plan shows as a target; sets fill in as you actually do them,
    /// each one prefilling the next — 3x5 becomes tap, tap, tap.
    private func applyPrescription() {
        guard let first = store.prescriptionRequest.first else { return }
        // Sets landed for another lift are not thrown away for a plan: ask.
        // The request stays in the store until the answer.
        if !sets.isEmpty && !name.isEmpty {
            pendingReplace = .prescription
            return
        }
        // A prescription is for today, whatever day was open before it: a
        // past day picked for a correction must not swallow a whole session.
        date = Date()
        dateChosen = false
        store.recordPlan(store.prescriptionRequest, on: date)
        queue = Array(store.prescriptionRequest.dropFirst())
        store.prescriptionRequest = []
        restStart = nil
        load(prescription: first)
    }

    /// Put a prescribed exercise in the input area. Leaves the rest timer alone on
    /// purpose: between the last set of one lift and the first of the next you're
    /// resting too, and the clock that started at that last set should keep going.
    private func load(prescription rx: ExerciseEntry) {
        releaseMeasured()
        name = rx.name
        // Already done today: the plan adds to what's logged rather than
        // replacing it, so the sets on file come along and the plan follows them.
        let logged = loggedToday(rx.name)
        editing = lineRef(logged)
        let done = logged?.sets ?? []
        sets = done
        plan = done + rx.sets
        isBodyweight = rx.sets.first?.isBodyweight ?? false
        prefill(rx.sets.first)
        // The lock screen names the lift and its next set; both just changed.
        syncRest()
    }

    private func prefill(_ set: WorkSet?) {
        guard let set else { return }
        // A closure, not `.map(WorkSet.formatWeight)`: passing the method as a
        // function value drops the caller's actor isolation, which the MainActor-
        // by-default app target rejects. Same fix as parseSet in WorkoutParser.
        weightText = set.weight.map { WorkSet.formatWeight($0) } ?? ""
        addedText = set.added.flatMap { $0 > 0 ? WorkSet.formatWeight($0) : nil } ?? ""
        repsText = String(set.reps)
    }

    /// A set BarVelo measured: its load and reps into the fields, for the
    /// usual tap, which puts the speeds on that set until Finish writes them to
    /// velocity.md. Only onto the same lift, under any spelling, or an empty
    /// input area — a set measured for one lift is never landed on another;
    /// then, and for a measurement replaced before it was landed, the speeds
    /// are queued at once with no set number. The same handoff twice is one set.
    private func applyVelocity() {
        guard let v = store.velocityRequest else { return }
        store.velocityRequest = nil
        guard !(currentDraft?.holds(v) ?? false) else { return }
        let sameLift = !name.isEmpty && Analytics.matches(name, v.lift)
        guard sameLift || (name.isEmpty && sets.isEmpty) else {
            store.enqueueVelocity([v])
            return
        }
        releaseMeasured()
        // The lift as this log spells it, when it has before: BarVelo sends
        // the canonical name, which may not be the lifter's.
        if !sameLift { switchLift(to: loggedToday(v.lift)?.name ?? store.lastEntry(for: v.lift, before: date)?.name ?? v.lift) }
        isBodyweight = v.load == nil
        weightText = v.load.map { WorkSet.formatWeight($0) } ?? ""
        addedText = v.added.map { WorkSet.formatWeight($0) } ?? ""
        // The reps typed or planned before filming stand: a camera can miss or add a
        // rep, and one tap would land its count. A different count is shown instead.
        if let planned = Int(repsText.trimmingCharacters(in: .whitespaces)), planned > 0 {
            repsNote = planned == v.reps ? nil : "BarVelo counted \(v.reps) · you had \(planned)"
        } else {
            repsText = String(v.reps)
            repsNote = nil
        }
        measured = v
        // The set may already be landed: tapped, or from the lock screen,
        // while BarVelo was measuring it. Offer it the speeds.
        attachOffer = sameLift ? v.attachCandidate(sets: sets, measurements: measurements,
                                                   setsWhenOpened: setsWhenMeasureOpened).map { sets[$0].id } : nil
        setsWhenMeasureOpened = nil
    }

    /// "attach to set N": the held speeds go on that set, already landed, and
    /// the fields go back to lining up the next one.
    private func attachHeld(to id: UUID) {
        guard var d = currentDraft, d.attachHeld(to: id) else { return }
        measurements = d.measurements ?? [:]
        measured = d.measured
        repsNote = d.repsNote
        attachOffer = d.attachOffer
        repsText = ""
        if let plan, sets.count < plan.count { prefill(plan[sets.count]) }
    }

    /// A measurement held but not landed, when the lift it was for goes:
    /// kept, unnumbered, rather than dropped or landed on the next lift.
    private func releaseMeasured() {
        guard let held = measured else { return }
        measured = nil
        repsNote = nil
        attachOffer = nil
        store.enqueueVelocity([held])
    }

    /// "reps left?" as chips: fail · 0 · 1 · 2 · 3+, the answer (BarVelo's,
    /// if it sent one) lit; a lit chip tapped again takes the answer back.
    private func repsLeftChips(_ current: VelocitySet.Left?, set: @escaping (VelocitySet.Left?) -> Void) -> some View {
        let picked = VelocitySet.RepsLeftChoice(current)
        return HStack(spacing: 6) {
            Text("reps left?").font(.caption).foregroundStyle(.secondary)
            ForEach(VelocitySet.RepsLeftChoice.allCases.filter { $0 != .none }, id: \.self) { c in
                Button(c.short) { set(c == picked ? nil : c.left) }
                    .buttonStyle(c == picked ? .panelProminent : .panel)
                    .controlSize(.small)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .accessibilityLabel(c.label)
                    .accessibilityAddTraits(c == picked ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var barVeloInstalled: Bool {
        UIApplication.shared.canOpenURL(VelocitySet.measureURL(lift: "", load: nil, reps: nil))
    }

    /// Film the next set in BarVelo, which comes back with the speeds.
    private var measureCard: some View {
        VStack(spacing: 8) {
            if let measured {
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                    Text(measured.summary).monospacedDigit()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let repsNote {
                    HStack(spacing: 8) {
                        Text(repsNote)
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                        Spacer()
                        // One tap to take BarVelo's count instead.
                        Button("use \(measured.reps)") {
                            repsText = String(measured.reps)
                            self.repsNote = nil
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.panel)
                        .controlSize(.small)
                    }
                }
                repsLeftChips(measured.left) { self.measured?.left = $0 }
                if let id = attachOffer, let idx = sets.firstIndex(where: { $0.id == id }),
                   measurements[id] == nil {
                    HStack(spacing: 8) {
                        Button("attach to set \(idx + 1)") { attachHeld(to: id) }
                            .buttonStyle(.panelProminent)
                        Button("it's the next set") { attachOffer = nil }
                            .buttonStyle(.panel)
                    }
                    .font(.caption.weight(.semibold))
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if measured.isFromNewerBarVelo {
                    Text("BarVelo is newer than Grepp — update Grepp")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !name.isEmpty, barVeloInstalled {
                // A barbell lift without its weight would come back as bodyweight.
                let needsWeight = !isBodyweight && parsedWeight == nil
                Button {
                    setsWhenMeasureOpened = sets.count
                    UIApplication.shared.open(VelocitySet.measureURL(
                        lift: MuscleMap.canonical(name),
                        load: isBodyweight ? nil : parsedWeight,
                        added: isBodyweight ? parsedAdded : nil,
                        reps: parsedReps ?? plan.flatMap { sets.count < $0.count ? $0[sets.count].reps : nil }))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                        Text(needsWeight ? "measure bar velocity · enter the weight first" : "measure bar velocity")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(needsWeight)
            }
        }
    }

    /// Pull a "edit this past entry" request from History into the input area.
    private func applyEditRequest() {
        guard let req = store.editRequest else { return }
        let key = Session.dateFormatter.string(from: req.date)
        if let session = store.sessions.first(where: { $0.dateString == key }) {
            // The very line History opened — the back-off line, not the
            // first squat of the day — else the lift by name as before.
            let exercises = session.exercises
            let ex = req.line.flatMap { $0.index(in: exercises) }.map { exercises[$0] }
                ?? exercises.first(where: { $0.name.caseInsensitiveCompare(req.name) == .orderedSame })
            if let ex { edit(ex, on: req.date, line: LineRef(ex, in: session)) }
        }
        store.editRequest = nil
    }

    /// A view can outlive the day it was made on, and a lift opened from History
    /// leaves its date behind. With nothing in flight, the date is today again.
    private func refreshDay() {
        let idle = name.isEmpty && sets.isEmpty && queue.isEmpty
        if DayGuard.shouldReset(date: date, chosen: dateChosen, idle: idle) { date = Date() }
    }

    /// Where the log lives, in the words the Files app or GitHub uses.
    private var logHome: String {
        switch store.storage {
        case .icloud: return "Files ▸ Grepp ▸ training.md"
        case .github: return "\(store.owner)/\(store.repo) ▸ \(store.path)"
        case .drive: return "Google Drive ▸ Grepp ▸ \(store.path)"
        }
    }

    /// The first thing a new lifter sees. An empty file looks like a broken one
    /// until someone says it's meant to be, so this says it, once, and goes the
    /// moment the first exercise lands.
    private var emptyLogCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Barbell(height: 18)
                    Text("your log is empty, and that's the point")
                        .font(.caption.weight(.heavy)).tracking(1)
                        .foregroundStyle(.secondary)
                }
                Text("It fills with what you lift, one line per lift per day, in a text file you own at \(logHome).")
                    .font(.subheadline)
                Text("2026-09-11 squat 60x5 60x5 60x5")
                    .font(.system(.footnote, design: .monospaced).weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.corner))
                    .tileEdge()
                Text("Trained before? The Coach can bring your last few weeks in.")
                    .font(.subheadline)
                Button {
                    store.selectedTab = 3
                } label: {
                    Label("bring my history in", systemImage: "bubble.left.and.bubble.right")
                        .font(.footnote.weight(.bold))
                }
                .buttonStyle(.panel)
                .tint(Theme.accent)
            }
        }
    }

    /// Said out loud whenever the sets are going somewhere other than today.
    private var dayBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundStyle(Theme.warning)
            Text("logging for \(pillLabel), not today")
                .font(.footnote.weight(.semibold))
            Spacer()
            Button("today") {
                date = Date()
                dateChosen = false
            }
            .font(.footnote.weight(.bold))
            .buttonStyle(.panel)
            .tint(Theme.warning)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.corner))
    }

    // MARK: - Header & Day row

    private var logHeader: some View {
        let sessionLive = isToday && store.sessionStart(on: date) != nil && store.sessionEnd(on: date) == nil
        let statusColor: Color = !store.pending.isEmpty
            ? Theme.warning
            : (sessionLive ? Theme.accent : Theme.progressing)
        let source = switch store.storage {
        case .icloud: "iCloud Drive"
        case .github: store.repo.isEmpty ? "GitHub" : store.repo
        case .drive: "Google Drive"
        }
        let detail: String = {
            if store.isBusy { return "\(source) · syncing…" }
            if !store.pending.isEmpty { return "\(source) · \(store.pending.count) pending" }
            if sessionLive { return "Session active · \(source)" }
            return "\(source) · \(store.sessions.count) sessions"
        }()

        return ScreenHeader("grepp", subtitle: detail, statusColor: statusColor) {
            HeaderCircleButton(systemName: "arrow.clockwise",
                               accessibilityLabel: "Reload log",
                               isSpinning: isSpinning) {
                withAnimation(.easeInOut(duration: 0.55)) { isSpinning = true }
                Task {
                    await store.load()
                    isSpinning = false
                }
            }
        }
    }

    // MARK: - Day and session clock

    /// The day being logged and today's clock, side by side and the same
    /// size: big enough to read from arm's length, one row of the page.
    private var dayRow: some View {
        HStack(spacing: 10) {
            datePill
            if isToday { sessionClockPill }
        }
    }

    /// Our own pill, not the system picker's: that one writes "18 Oct 2026"
    /// however it's asked. A tap opens the calendar.
    private var datePill: some View {
        Button { pickingDate = true } label: {
            Label(pillLabel, systemImage: "calendar")
                .foregroundStyle(isToday ? Color.primary : Theme.warning)
                .rowPill()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Logging for \(dayLabel), change day")
        .popover(isPresented: $pickingDate) {
            DatePicker("Day",
                       selection: Binding(get: { date },
                                          set: { date = $0; dateChosen = true; pickingDate = false }),
                       displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(Theme.accent)
                .padding()
                .frame(minWidth: 320)
                .presentationCompactAdaptation(.popover)
        }
    }


    /// The day's clock, as small as the date pill beside it: "start" until
    /// tapped (or until the first set lands), then the time in the gym. The
    /// same start is the length Strava and Health are given.
    @ViewBuilder private var sessionClockPill: some View {
        if let start = store.sessionStart(on: date) {
            let stopped = store.sessionEnd(on: date)
            let started = start.formatted(date: .omitted, time: .shortened)
            HStack(spacing: 6) {
                Button { showingClock = true } label: {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        let seconds = Int((stopped ?? context.date).timeIntervalSince(start))
                        // Past six hours it isn't a session in progress any more.
                        Label(seconds < 6 * 3600 ? sessionClock(seconds) : started, systemImage: "stopwatch")
                            .monospacedDigit()
                            .foregroundStyle(stopped == nil ? Theme.accent : Color.primary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .accessibilityLabel(stopped == nil ? "Session clock, started \(started)" : "Session stopped, started \(started)")
                // Its own button, one tap: done is done.
                if stopped == nil {
                    Button { store.stopSession(on: date) } label: {
                        Image(systemName: "stop.fill")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Stop the session clock")
                }
            }
            .buttonStyle(.plain)
            // Clear of the capsule's curve, not sitting on it.
            .padding(.horizontal, 14)
            .rowPill()
            .confirmationDialog(stopped.map { "Started \(started), stopped \($0.formatted(date: .omitted, time: .shortened))" } ?? "Started \(started)",
                                isPresented: $showingClock, titleVisibility: .visible) {
                if stopped != nil {
                    Button("Resume") { store.resumeSession(on: date) }
                } else {
                    Button("Stop session") { store.stopSession(on: date) }
                }
                if todayExercises.isEmpty && sets.isEmpty {
                    Button("Reset clock", role: .destructive) { store.clearSessionStart(on: date) }
                }
                Button("OK", role: .cancel) {}
            }
        } else {
            Button { store.startSession() } label: {
                Label("start", systemImage: "stopwatch")
                    .foregroundStyle(.secondary)
                    .rowPill()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start the session clock")
        }
    }

    /// "42:13", or "1:02:13" past the hour.
    private func sessionClock(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: - Section label

    private func sectionLabel(_ text: String) -> some View {
        HStack {
            Eyebrow(text)
            Spacer()
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }

    // MARK: - Today's session

    private var todaySessionCard: some View {
        Panel(glow: Theme.accent) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    Eyebrow("today's session")
                    Spacer()
                    Text("\(todayExercises.count == 1 ? "1 lift" : "\(todayExercises.count) lifts") · \(todaySetCount) sets")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.dim)
                }
                let records = Analytics.records(in: store.sessions)[Session.dateFormatter.string(from: date)] ?? [:]
                VStack(spacing: 8) {
                    ForEach(todayExercises) { ex in
                        Button {
                            edit(ex, on: date, line: lineRef(ex))
                        } label: {
                            HStack(spacing: 10) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Theme.accent)
                                    .frame(width: 3, height: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        Text(Theme.readableName(ex.name))
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        if let record = records[MuscleMap.canonical(ex.name)] { RecordBadge(record: record) }
                                    }
                                    Text(ex.sets.map(\.token).joined(separator: "  "))
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Theme.dim)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "pencil")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 12)
                            .insetTile()
                        }
                        .buttonStyle(.cardPress)
                    }
                }
                if stravaEnabled, strava.isConnected { stravaRow }
            }
        }
    }

    private var todaySetCount: Int { todayExercises.reduce(0) { $0 + $1.sets.count } }

    // MARK: - Strava

    /// Post the day to Strava as a Weight Training activity with the lines in
    /// its description. Posted already, and grown since: the same button
    /// updates it rather than posting twice.
    private var stravaRow: some View {
        let posted = store.stravaActivity(on: date) != nil
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                Task { await postToStrava() }
            } label: {
                HStack(spacing: 8) {
                    if strava.isBusy { ProgressView().controlSize(.small) }
                    Text(posted ? "Update on Strava" : "Post to Strava")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.panel)
            .tint(Theme.strava)
            .disabled(strava.isBusy || todayExercises.isEmpty)
            if let stravaStatus {
                Text(stravaStatus).font(.caption2).foregroundStyle(.secondary)
            }
            if let stravaError {
                Text(stravaError).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
    }

    private func postToStrava() async {
        stravaError = nil
        stravaStatus = nil
        do {
            switch try await StravaPoster.post(Session(date: date, exercises: todayExercises), store: store, strava: strava) {
            case .posted: stravaStatus = "Posted to Strava ✓"
            case .updated: stravaStatus = "Updated on Strava ✓"
            }
        } catch {
            stravaError = error.localizedDescription
        }
    }

    // MARK: - Exercise selector

    private var exerciseCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    focus = nil
                    showingPicker = true
                } label: {
                    HStack(spacing: 12) {
                        IconBadge(systemName: "dumbbell.fill",
                                  color: name.isEmpty ? Theme.dim : Theme.accent,
                                  size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name.isEmpty ? "Choose lift" : Theme.readableName(name))
                                .font(Theme.display(min(liftNameSize, 24), weight: .bold))
                                .foregroundStyle(name.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                            if name.isEmpty {
                                Text("Tap to pick from history or library")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.dim)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 30, height: 30)
                            .background(Theme.accent.opacity(0.12), in: Circle())
                    }
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: "lift", in: pickerZoom)
                if let plan {
                    Label {
                        Text("plan  " + plan.map(\.token).joined(separator: "  "))
                            .font(.system(.footnote, design: .monospaced).weight(.semibold))
                    } icon: {
                        Image(systemName: "target")
                    }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                if let last = lastEntry {
                    Label {
                        Text("last  " + last.sets.map(\.token).joined(separator: "  "))
                            .font(.system(.footnote, design: .monospaced).weight(.semibold))
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                // The way up to the first working set, from the plan's top
                // set or the weight in the field, with plates a side in
                // brackets. Only before the first set lands: once the lift is
                // under way the warm-up is behind you.
                if sets.isEmpty, !isBodyweight, let top = plan?.first?.weight ?? parsedWeight,
                   let rungs = WarmUp.ramp(to: top, bar: effectiveBar, inventory: inventory) {
                    Label {
                        Text("warm-up  " + WarmUp.line(rungs, bar: effectiveBar))
                            .font(.system(.footnote, design: .monospaced).weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "flame")
                    }
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityLabel("warm-up: " + WarmUp.line(rungs, bar: effectiveBar))
                }
            }
        }
    }

    // MARK: - Add set

    private var addSetCard: some View {
        Card(glow: Theme.accent) {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    if isBodyweight {
                        bigField(title: "added", unit: "kg", text: $addedText,
                                 hint: ghost?.added.map { WorkSet.formatWeight($0) },
                                 keyboard: .decimalPad, focusValue: .weight)
                    } else {
                        bigField(title: "weight", unit: "kg", text: $weightText,
                                 hint: ghost?.weight.map { WorkSet.formatWeight($0) },
                                 keyboard: .decimalPad, focusValue: .weight)
                    }
                    bigField(title: "reps", unit: "reps", text: $repsText,
                             hint: ghost.map { String($0.reps) },
                             keyboard: .numberPad, focusValue: .reps)
                }

                // What to load, the moment there's a weight in the field — and the
                // bar menu with it, even when the weight is under the bar, since
                // that is exactly when a lighter bar needs picking.
                if !isBodyweight, let target = parsedWeight {
                    plateLine(PlateMath.load(target, bar: effectiveBar, inventory: inventory))
                }

                // The one thing you do most on this screen, so it's the one
                // glass button — but only once there's a set to add: a disabled
                // glass button fades to nothing and reads as broken, so until
                // then it's a visible, muted pill.
                let addSetButton = Button { addSet() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .symbolEffect(.bounce, value: setAdded)
                        Text("add set")
                    }
                    .font(.subheadline.weight(.heavy)).tracking(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                }
                .tint(Theme.accent)
                .disabled(!canAddSet)
                if canAddSet {
                    addSetButton.buttonStyle(.panelProminent)
                } else {
                    addSetButton.buttonStyle(.panel)
                }

                measureCard

                // Muted, secondary control — only relevant for the odd bodyweight lift.
                Button {
                    isBodyweight.toggle()
                    if isBodyweight { weightText = "" } else { addedText = "" }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isBodyweight ? "checkmark.circle.fill" : "circle")
                        Text("bodyweight exercise")
                    }
                    .font(.caption)
                    .foregroundStyle(isBodyweight ? Theme.accent : .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Rest timer

    private var restTimerCard: some View {
        TimelineView(.periodic(from: restStart ?? Date(), by: 1)) { context in
            let elapsed = restSeconds(at: context.date)
            let due = elapsed >= restTarget
            let label: String = due ? "READY" : "REST"
            let progress = Double(min(elapsed, restTarget)) / Double(max(restTarget, 1))
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(label)
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.4)
                            .foregroundStyle(due ? Theme.onAccent.opacity(0.9) : Theme.dim)
                        Text(clock(elapsed))
                            .font(Theme.display(min(restClockSize, 36), weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .layoutPriority(1)
                            .foregroundStyle(due ? Theme.onAccent : Theme.accent)
                            .contentTransition(.numericText())
                            .animation(.snappy, value: elapsed)
                    }
                    Spacer(minLength: 8)
                    restTargetMenu
                    Button { restStart = Date() } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(due ? Theme.onAccent : .primary)
                            .frame(width: 34, height: 34)
                            .background(due ? Theme.onAccent.opacity(0.18) : Theme.raised, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Restart rest")
                    Button { restStart = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(due ? Theme.onAccent.opacity(0.85) : Theme.dim)
                            .frame(width: 34, height: 34)
                            .background(due ? Theme.onAccent.opacity(0.18) : Theme.raised, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("End rest")
                }
                PrecisionMeterBar(
                    progress: progress,
                    accent: due ? Theme.onAccent : Theme.accent,
                    secondaryAccent: due ? Theme.onAccent.opacity(0.85) : Theme.accentSoft,
                    height: 6,
                    trackColor: due ? Theme.onAccent.opacity(0.24) : Theme.raised
                )
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                        .fill(due ? Theme.accent : Theme.surface)
                    if !due {
                        RadialGradient(
                            colors: [Theme.accent.opacity(0.14), .clear],
                            center: .topLeading,
                            startRadius: 4,
                            endRadius: 180
                        )
                        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .strokeBorder(due ? Theme.onAccent.opacity(0.28) : Theme.accent.opacity(0.30), lineWidth: 1)
            )
            .shadow(color: (due ? Theme.accent : .black).opacity(due ? 0.35 : 0.14), radius: 12, x: 0, y: 4)
            .scaleEffect(due && elapsed % 2 == 0 ? 1.015 : 1)
            .animation(.easeInOut(duration: 0.5), value: elapsed)
            .animation(.snappy, value: due)
            .sensoryFeedback(.success, trigger: due) { wasDue, isDue in !wasDue && isDue }
        }
    }

    /// Any rest, set on a wheel: minutes and seconds in fives, up to ten
    /// minutes. The pill opens it; the wheel writes as it turns.
    private var restTargetMenu: some View {
        Button { pickingRest = true } label: {
            Label(clock(restTarget), systemImage: "timer")
                .font(.footnote.weight(.heavy))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .popover(isPresented: $pickingRest) {
            HStack(spacing: 0) {
                Picker("Minutes", selection: Binding(get: { restTarget / 60 },
                                                     set: { restTarget = max(5, $0 * 60 + restTarget % 60) })) {
                    ForEach(0...10, id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Seconds", selection: Binding(get: { restTarget % 60 / 5 * 5 },
                                                     set: { restTarget = max(5, restTarget / 60 * 60 + $0) })) {
                    ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { Text(String(format: "%02d s", $0)).tag($0) }
                }
            }
            .pickerStyle(.wheel)
            .monospacedDigit()
            .frame(width: 260, height: 180)
            .padding(.horizontal)
            .presentationCompactAdaptation(.popover)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rest target")
        .accessibilityValue(clock(restTarget))
    }

    /// Keep the world outside the app in step with the clock: the "rest's up"
    /// notification set for when the target lands, and the Live Activity that
    /// shows the countdown on the lock screen. Both move if the target changes
    /// mid-rest and go away when the rest ends. Neither shows in the foreground —
    /// there, the card is the clock.
    private func syncRest() {
        RestSignals.sync(currentDraft, target: restTarget)
    }

    private func restSeconds(at now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(restStart ?? now)))
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Current sets

    private var setsCard: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Eyebrow("current sets")
                    Spacer()
                    Text("\(sets.count) \(sets.count == 1 ? "set" : "sets")")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.dim)
                }
                VStack(spacing: 8) {
                    ForEach(Array(sets.enumerated()), id: \.element.id) { idx, set in
                        HStack(spacing: 12) {
                            Text("\(idx + 1)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 28, height: 28)
                                .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Theme.accent.opacity(0.30), lineWidth: 1)
                                )
                            Text(set.loadLabel)
                                .font(.system(size: 16, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            if let m = measurements[set.id] {
                                // Reps left can still be answered here, until Finish.
                                Menu {
                                    Text(m.summary)
                                    Picker("reps left?", selection: Binding(
                                        get: { VelocitySet.RepsLeftChoice(m.left) },
                                        // An unchanged pick keeps BarVelo's own count (5 shows as 3+).
                                        set: { c in
                                            if c != VelocitySet.RepsLeftChoice(measurements[set.id]?.left) {
                                                measurements[set.id]?.left = c.left
                                            }
                                        })) {
                                        ForEach(VelocitySet.RepsLeftChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "gauge.with.dots.needle.67percent")
                                        if let left = m.left { Text(VelocitySet.RepsLeftChoice(left).short) }
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.accent)
                                }
                                .accessibilityLabel("Bar velocity measured")
                                .accessibilityValue(m.left.map { VelocitySet.RepsLeftChoice($0).label } ?? "reps left not answered")
                            }
                            if let record = record(at: idx) { RecordBadge(record: record) }
                            Spacer()
                            Text("× \(set.reps)")
                                .font(Theme.display(18, weight: .bold))
                                .monospacedDigit()
                            Button {
                                withAnimation(.snappy) { sets.removeAll { $0.id == set.id } }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.red.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 12)
                        .insetTile()
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                                .fill(Theme.accent.opacity(flashedSet == set.id ? 0.22 : 0))
                                .allowsHitTesting(false)
                        )
                        // Drops in from the readout above and settles with a bounce.
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.6, anchor: .top).combined(with: .opacity)
                                .combined(with: .offset(y: -24)),
                            removal: .opacity.combined(with: .scale(scale: 0.9))))
                    }
                }
                Button {
                    if let last = sets.last {
                        land(WorkSet(weight: last.weight, added: last.added, reps: last.reps), repeating: true)
                    }
                } label: {
                    Label("repeat last set", systemImage: "arrow.uturn.down")
                        .font(.footnote.weight(.semibold))
                }
                .tint(Theme.accent)
            }
        }
    }

    // MARK: - Finish

    private var finishButton: some View {
        Button {
            Task { await finishExercise() }
        } label: {
            HStack {
                if store.isBusy { ProgressView().tint(Theme.onAccent) }
                Text(finishTitle)
                    .font(.headline.weight(.heavy)).tracking(0.5)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
        }
        // Quiet on purpose: it's pressed once a lift, and it sits right under
        // the sets, where a thumb heading for "add set" lands. Add set is the
        // loud one.
        .buttonStyle(.panel)
        .tint(Theme.accent)
        .disabled(!canFinish)
    }

    private var upNextLabel: String {
        let names = queue.map { Theme.readableName($0.name) }.joined(separator: " · ")
        return "next  " + names
    }

    /// The rest of the handed-over session. Dismissable: going off-script is
    /// allowed, and so is deciding you're done.
    private var upNext: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right")
            Text(upNextLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Button { queue = [] } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    private var finishTitle: String {
        let alreadyLogged = todayExercises.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        // The day is on the pill and the banner already; the button names the act.
        return alreadyLogged ? "update lift" : "finish lift"
    }

    // MARK: - Helpers

    /// The set this one would repeat: the same set last time, else its last
    /// set. Shown faintly in the empty fields as a hint, never entered.
    private var ghost: WorkSet? {
        guard let last = lastEntry?.sets, !last.isEmpty else { return nil }
        return sets.count < last.count ? last[sets.count] : last.last
    }

    /// A big readout: a soft well with the number large in the serif, its unit
    /// beside it. Empty, it shows last time's figure faintly instead of a "0"
    /// that reads as a value. The live field gets a terracotta ring.
    private func bigField(title: String, unit: String, text: Binding<String>, hint: String?,
                          keyboard: UIKeyboardType, focusValue: Field) -> some View {
        let focused = focus == focusValue
        return VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(focused ? Theme.accent : Theme.dim)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // While typing, the field; otherwise a Text over it, so a number
                // that changes under you — the next set prefilled, another lift
                // picked — rolls like a counter instead of snapping. A text field
                // can't animate its own digits.
                ZStack(alignment: .leading) {
                    TextField(text: text, prompt: Text(hint ?? "–").foregroundStyle(.tertiary)) {
                        Text(title)
                    }
                    .keyboardType(keyboard)
                    .focused($focus, equals: focusValue)
                    .foregroundStyle(.primary)
                    // Not quite 0: a fully clear view leaves VoiceOver, and
                    // then there's no field to find. 1% under the readout's
                    // own glyphs can't be seen.
                    .opacity(focused ? 1 : 0.01)
                    if !focused {
                        Text(text.wrappedValue.isEmpty ? (hint ?? "–") : text.wrappedValue)
                            .foregroundStyle(text.wrappedValue.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                            .contentTransition(.numericText())
                            .accessibilityHidden(true)
                    }
                }
                .font(Theme.display(min(fieldNumberSize, 52), weight: .semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                // Only the readout rolls. While typing, the field's width
                // must keep up with each key, or digits clip behind it.
                .animation(focused ? nil : .smooth(duration: 0.6), value: text.wrappedValue)
                .animation(focused ? nil : .smooth(duration: 0.6), value: hint)
                // As wide as the number, so the unit sits right after it;
                // a tap anywhere in the window still focuses it.
                .fixedSize(horizontal: true, vertical: false)
                Text(unit)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.dim)
                    .fixedSize()
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: min(fieldHeight, Theme.bigFieldHeight * 1.6) + 20)
        // A soft well in the card; subtle hairline normally, terracotta ring when focused.
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.tileCorner, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.rule.opacity(0.75), lineWidth: focused ? 1.5 : 1)
        )
        .animation(.smooth(duration: 0.3), value: focused)
        .contentShape(Rectangle())
        .onTapGesture { focus = focusValue }
    }

    private func addSet() {
        guard let reps = parsedReps else { return }
        let added = isBodyweight ? parsedAdded : nil
        land(WorkSet(weight: isBodyweight ? nil : parsedWeight,
                     added: (added ?? 0) > 0 ? added : nil,
                     reps: reps))
    }

    /// The day is settled: do what the dialog interrupted.
    private func resume(_ check: DayCheck) {
        switch check {
        case .set(let set): land(set)
        case .finish: Task { await finishExercise() }
        }
    }

    /// A set is done: record it, start the rest, feel it, and line up the next.
    /// The one path for both add-set and repeat-last. `repeating`: the last set
    /// again, which takes held speeds only at their load — a measurement of a
    /// heavier set isn't this one.
    private func land(_ set: WorkSet, repeating: Bool = false) {
        // The first set of a lift is where a wrong day gets caught — before
        // anything is on the clock, not after the whole lift is done.
        if sets.isEmpty, needsDayCheck {
            dayCheck = .set(set)
            return
        }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.65)) {
            sets.append(set)
            flashedSet = set.id
        }
        Task {
            try? await Task.sleep(for: .milliseconds(1000))
            withAnimation(.easeOut(duration: 0.8)) {
                if flashedSet == set.id { flashedSet = nil }
            }
        }
        // Only now do the typed reps go: a Cancel in the day dialog keeps them.
        repsText = ""
        // Measured in BarVelo: the speeds ride on this very set, and Finish
        // numbers them by where it sits then. Measured for another lift, they
        // are kept without a set. A repeat at another load leaves them held
        // for the set they were measured on.
        if let held = measured {
            if Analytics.matches(name, held.lift) {
                if !repeating || held.matchesLoad(of: set) {
                    measurements[set.id] = held
                    measured = nil
                    repsNote = nil
                }
            } else {
                store.enqueueVelocity([held])
                measured = nil
                repsNote = nil
            }
        }
        attachOffer = nil
        focus = nil
        // The day's clock starts only for today's session — a set corrected on
        // a past day must not make that day "the session in progress".
        if isToday { store.noteSetLanded(on: date) }
        if record(at: sets.count - 1) != nil { recordSet += 1 }
        restStart = Date()   // start resting the moment a set lands
        setAdded += 1
        if let plan, sets.count < plan.count { prefill(plan[sets.count]) }
    }

    /// Is the set at `index` a personal record? Judged against every other day
    /// plus the sets landed before it today. Today's own committed copy of this
    /// exercise is left out, so re-logging it doesn't compare a set to itself.
    private func record(at index: Int) -> Analytics.Record? {
        let key = Session.dateFormatter.string(from: date)
        let past = store.sessions.filter { $0.dateString != key }
        return Analytics.record(for: sets[index], exercise: name, in: past, plus: Array(sets[..<index]))
    }


    /// "per side  25 · 5 · 2.5 · 1.25" for the weight in the field, or "empty bar".
    /// When the exact weight can't be made from a standard set, the nearest load
    /// below and what it actually weighs: "per side  25 · 5 · 2.5  ≈ 85".
    private func plateLine(_ load: PlateMath.Load?) -> some View {
        let text: String
        if let load, load.perSide.isEmpty {
            text = "empty bar"
        } else if let load {
            let plates = load.perSide.map { PlateMath.label($0) }.joined(separator: " · ")
            let approx = load.isApproximate ? "  ≈ \(PlateMath.label(load.total))" : ""
            text = "per side  " + plates + approx
        } else if let target = parsedWeight, target > effectiveBar {
            text = "more than a rack holds"
        } else {
            text = "lighter than the bar"
        }
        // One line while the plates and the bar pill fit side by side; when
        // five plates a side push the pill off the edge, the plates take the
        // line and the pill drops under them, still on the right.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                plateLabel(text).fixedSize()
                Spacer(minLength: 8)
                barMenu
            }
            VStack(alignment: .leading, spacing: 6) {
                plateLabel(text).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    barMenu
                }
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private func plateLabel(_ text: String) -> some View {
        Label {
            Text(text)
                .font(.system(.footnote, design: .monospaced).weight(.semibold))
        } icon: {
            Image(systemName: "circlebadge.2.fill")
        }
    }

    /// Always names the bar, and it's a menu: a different bar for *this* exercise
    /// is set right here and remembered for it. The default lives in Settings.
    /// Disabled until an exercise is chosen — there's nothing to remember it for.
    private var barMenu: some View {
        Menu {
            ForEach(PlateMath.bars, id: \.self) { kg in
                Button { barOverrides.set(kg, for: name) } label: {
                    if kg == effectiveBar {
                        Label("\(PlateMath.label(kg)) kg", systemImage: "checkmark")
                    } else {
                        Text("\(PlateMath.label(kg)) kg")
                    }
                }
            }
            Divider()
            Button { barOverrides.set(nil, for: name) } label: {
                Text("Default · \(PlateMath.label(barWeight)) kg")
            }
        } label: {
            HStack(spacing: 4) {
                Text("\(PlateMath.label(effectiveBar)) bar")
                    .font(.system(.footnote, design: .monospaced).weight(.semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.bold))
            }
            .foregroundStyle(barOverrides.bar(for: name) == nil ? Color.secondary : Theme.accent)
            .pill()
            .fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(name.isEmpty)
        .accessibilityLabel("Bar")
        .accessibilityValue("\(PlateMath.label(effectiveBar)) kg")
    }

    /// Open a logged lift for editing — unless sets are landed and
    /// unfinished, in which case ask before they go. The same lift counts:
    /// last week's bench opened over today's would take today's sets with it.
    /// Only the line already in hand opens without asking.
    private func edit(_ ex: ExerciseEntry, on day: Date, line: LineRef?) {
        if !sets.isEmpty, line == nil || line != editing {
            pendingReplace = .edit(ex, day, line)
            return
        }
        // A planned lift with nothing landed yet isn't lost to the edit: it
        // goes back to the front of the queue and returns once the edit is done.
        if let plan, sets.isEmpty, !name.isEmpty, !Analytics.matches(name, ex.name) {
            queue.insert(ExerciseEntry(name: name, sets: plan), at: 0)
        }
        date = day
        dateChosen = true   // opened from that day on purpose
        loadForEditing(ex)
        editing = line
    }

    /// Switching exercise starts a fresh set list for the new movement — or,
    /// for a lift already logged today, its sets as they stand: finishing
    /// updates that line, never replaces it blind.
    private func switchLift(to picked: String) {
        if picked.caseInsensitiveCompare(name) != .orderedSame {
            releaseMeasured()
            let done = loggedToday(picked)
            editing = lineRef(done)
            sets = done?.sets ?? []
            if let first = done?.sets.first { isBodyweight = first.isBodyweight }
            plan = nil
            restStart = nil
            // A day opened for one lift was chosen for that lift;
            // another lift has to be confirmed for it again.
            dateChosen = false
        }
        name = picked
    }

    /// The lifter chose: what was held goes ahead, over the landed sets.
    private func resume(_ replace: Replace) {
        switch replace {
        case .pick(let picked):
            sets = []
            switchLift(to: picked)
        case .prescription:
            sets = []
            applyPrescription()
        case .edit(let ex, let day, let line):
            sets = []
            edit(ex, on: day, line: line)
        }
    }

    /// Load an already-logged exercise back into the input area so its sets can be edited.
    private func loadForEditing(_ ex: ExerciseEntry) {
        releaseMeasured()
        name = ex.name
        sets = ex.sets
        isBodyweight = ex.sets.first?.isBodyweight ?? false
        weightText = ""; addedText = ""; repsText = ""
        plan = nil
        restStart = nil
        syncRest()
    }

    private func finishExercise() async {
        // Caught at the first set as a rule; this is for a lift whose sets came
        // in some other way — a restored draft, the lock screen.
        if needsDayCheck {
            dayCheck = .finish
            return
        }
        let entry = ExerciseEntry(name: MuscleMap.key(name), sets: sets)
        let committed = sets
        let key = Session.dateFormatter.string(from: date)
        // The line it was opened from, if that was on this day; moved to
        // another day since, it's a fresh log there.
        let line = editing?.day == key ? editing : nil
        let day = date
        // The day's lines of the lift before the save, in case the saved line
        // can't be found after it.
        let linesBefore = todayExercises.filter { Analytics.matches($0.name, entry.name) }
        let result = await store.commit(entry, on: date, replacing: line,
                           message: "Log \(entry.name) \(key)")
        // Reset on a push OR an offline queue — both keep the entry; only a hard
        // failure leaves the input so the user can retry. Today's session card
        // keeps the record either way.
        if result != .failed {
            // A no-op when nothing was prescribed; an edit of a prescribed lift
            // still closes its plan.
            store.completePlan(entry, on: date)
            exerciseFinished += 1
            focus = nil
            // Today's session to Apple Health, when that is on: the whole
            // day as one workout, replaced as it grows.
            if isToday, let session = store.sessions.first(where: { $0.dateString == Session.dateFormatter.string(from: date) }) {
                Task { await HealthWriter.sync(session, store: store) }
            }
            // The day stays for the next lift — a backfill is several — but it
            // has to be confirmed again: one lift on purpose isn't the next.
            dateChosen = false
            // The line now reads as just written: the next update of this
            // lift replaces it, wherever on the day it sits.
            let same = todaySession.map { s in s.exercises.filter { Analytics.matches($0.name, entry.name) } } ?? []
            let hits = same.indices.filter { same[$0].sets == entry.sets }
            let pick = hits.first { $0 == (line?.occurrence ?? 0) } ?? hits.last
            editing = todaySession.flatMap { s in pick.map { LineRef(same[$0], in: s) } }
            // The speeds measured on this lift's sets, numbered now that the
            // line is saved (or queued): by where each set sits in it, after
            // the sets on the day's earlier lines of the lift. Queued for
            // velocity.md, which a busy or offline store writes later; never
            // a reason for Finish to fail.
            store.enqueueVelocity(VelocitySet.numbered(
                measurements, committed: committed,
                dayLinesOfLift: pick == nil ? linesBefore : same,
                occurrence: pick ?? line?.occurrence,
                lift: entry.name, on: day))
            for set in committed { measurements[set.id] = nil }
            // A set landed while the save was in flight — from the pad or the
            // lock screen — is not thrown away: the lift stays in hand with
            // every set shown, one more update away.
            guard sets == committed else { return }
            if !queue.isEmpty {
                // Straight on to the next prescribed lift, fields already filled.
                load(prescription: queue.removeFirst())
            } else {
                releaseMeasured()
                name = ""; sets = []; weightText = ""; addedText = ""; repsText = ""; isBodyweight = false
                plan = nil
                editing = nil
                restStart = nil
                // No refreshDay here: idle and unchosen, it would put the
                // date back to today under a backfill. The day check asks
                // at the next lift's first set instead.
            }
        }
    }
}

private extension View {
    /// One of the two pills at the top of the Log screen: each takes half the
    /// row, so the date and the clock are always the same size.
    func rowPill() -> some View {
        self
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.rule, lineWidth: 1))
    }
}
