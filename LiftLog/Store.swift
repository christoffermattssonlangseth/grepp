import Foundation
import SwiftUI
import Combine
import WidgetKit

/// App-wide state: config, the loaded sessions, and sync with wherever the
/// log lives — a GitHub repo or iCloud Drive, behind one `LogBackend`.
///
/// Offline-first: every write goes through a merge-on-remote push, but if the
/// network is unreachable the write is queued locally (`pending`) and the file's
/// last-known content is cached, so the app keeps working in a signal-dead gym
/// and syncs automatically on the next reconnect.
@MainActor
final class Store: ObservableObject {
    /// The one instance. The app's scene owns it as a StateObject, and the
    /// lock-screen intent — which the system performs in this process, scene
    /// or no scene — reaches it here.
    static let shared = Store()

    /// Where the log lives. Unset on a fresh install, which is what shows the
    /// first-run choice; a phone that already had a repo configured before this
    /// existed keeps GitHub without being asked.
    enum Storage: String, CaseIterable, Identifiable {
        case icloud, github, drive
        var id: String { rawValue }
        var title: String {
            switch self {
            case .icloud: return "iCloud Drive"
            case .github: return "GitHub repo"
            case .drive: return "Google Drive"
            }
        }
    }
    @AppStorage("storage") private var storageRaw = ""

    var storage: Storage {
        get {
            if let chosen = Storage(rawValue: storageRaw) { return chosen }
            return owner.isEmpty && repo.isEmpty ? .icloud : .github
        }
        set {
            storageRaw = newValue.rawValue
            objectWillChange.send()
            reloadFromCache()
        }
    }

    /// Nothing chosen and nothing configured: show the first-run choice.
    var needsSetup: Bool { storageRaw.isEmpty && owner.isEmpty && repo.isEmpty && token.isEmpty }

    /// The brief files can be written: iCloud, a GitHub repo with its token,
    /// or a signed-in Google Drive.
    var canWriteFiles: Bool {
        switch storage {
        case .icloud: return true
        case .github: return !owner.isEmpty && !repo.isEmpty && !token.isEmpty
        case .drive: return GoogleDrive.shared.isSignedIn
        }
    }

    // Config (token lives in Keychain, everything else in UserDefaults).
    @AppStorage("gh_owner") var owner = ""
    @AppStorage("gh_repo") var repo = ""
    @AppStorage("gh_path") var path = "training.md"
    @AppStorage("gh_branch") var branch = "main"

    /// Optional companion files to `training.md`, in the same repo and branch: how
    /// you want to be coached, and what you're working toward. Together they are the
    /// Coach tab's standing brief. Blank a path, or never create the file, and Coach
    /// just runs on its own defaults.
    @AppStorage("gh_coaching_path") var coachingPath = "coaching.md"
    @AppStorage("gh_goals_path") var goalsPath = "goals.md"
    @AppStorage("gh_research_path") var researchPath = "research.md"
    @AppStorage("gh_program_path") var programPath = "program.md"
    /// Bar velocities measured by BarVelo, one line per set. Written by the
    /// handoff, read by the coach; never edited in the brief screen.
    @AppStorage("gh_velocity_path") var velocityPath = "velocity.md"

    /// Claude workspace for the Coach tab. An identifier, not a secret, so it sits
    /// in UserDefaults beside the repo config. Only needed when the API key spans
    /// more than one workspace.
    @AppStorage("anthropic_workspace") var anthropicWorkspace = ""

    @Published var token: String = Keychain.get(account: "token") ?? ""

    /// Claude API key for the Coach tab. Also lives in the Keychain, under its own
    /// service — never in UserDefaults, and never in source (this repo is public).
    @Published var anthropicKey: String = CoachCredentials.stored ?? ""

    @Published private(set) var sessions: [Session] = [] {
        didSet { publishWidgetSnapshot() }
    }
    @Published private(set) var fileSHA: String?
    @Published var status: String = ""
    @Published var isBusy = false

    /// Outcome of the last brief-file save. Kept apart from `status`, which is
    /// about the log and its sync: the Log tab shows `status`, and a "Saved
    /// goals.md" from the Coach tab has no business appearing there.
    @Published private(set) var briefStatus: String = ""

    /// Writes that haven't reached GitHub yet, oldest first. Persisted across launches.
    @Published private(set) var pending: [PendingWrite] = []

    /// Contents of the four brief files, empty where there's no such file.
    /// Cached like the log so they survive a cold start with no signal.
    @Published private(set) var brief = CoachContext.Brief.none

    /// Drives the selected tab so views can jump between them (0 = Log … 4 = Settings).
    @Published var selectedTab = 0

    /// A "edit this past entry" request handed from History to the Log tab. The Log
    /// view consumes it (pre-fills date + exercise) and clears it.
    /// `line` pins which line, when the day has the lift on more than one.
    struct EditRequest: Equatable { var name: String; var date: Date; var line: LineRef? = nil }
    @Published var editRequest: EditRequest?

    /// Send the user to the Log tab pre-filled to edit a specific past exercise.
    func requestEdit(exercise name: String, on date: Date, line: LineRef? = nil) {
        editRequest = EditRequest(name: name, date: date, line: line)
        selectedTab = 0
    }

    /// Prescriptions from Coach handed to the Log tab, in order: exercises and
    /// the sets to do. Log loads the first as a target and advances to the next as
    /// each is finished — a whole session without leaving the tab. Every exercise
    /// still pushes on its own the moment it's done; only the *navigation* is
    /// batched, never the saves.
    @Published var prescriptionRequest: [ExerciseEntry] = []

    func requestLog(_ entries: [ExerciseEntry]) {
        prescriptionRequest = entries
        selectedTab = 0
    }

    /// An "open Your brief" request handed from Settings to the Coach tab, which
    /// consumes it and clears it. Same shape as `editRequest`: the brief is
    /// configured from Settings, but it belongs to Coach, which is where it's used.
    @Published var briefRequest = false

    func requestBrief() {
        briefRequest = true
        selectedTab = 3
    }

    /// An "open the Programme screen" request, from the setup once a
    /// starter programme is saved.
    @Published var programmeRequest = false

    func requestProgramme() {
        programmeRequest = true
        selectedTab = 3
    }

    /// A question handed to the Coach tab from elsewhere — Trends asking about
    /// a stall with the numbers attached. Coach consumes it and sends it.
    @Published var coachQuestion: String?

    func requestCoach(_ question: String) {
        coachQuestion = question
        selectedTab = 3
    }

    /// A set BarVelo measured and handed back. The Log tab consumes it: the
    /// load and rep count go into the fields, landed with the usual tap.
    /// Kept until the Log tab has taken it into its draft, so a kill in
    /// between doesn't lose the set.
    @Published var velocityRequest: VelocitySet? {
        didSet { SafeDefaults.store(velocityRequest, forKey: velocityRequestKey, in: defaults) }
    }

    /// Handoffs already taken, kept across launches. The same URL delivered
    /// twice — a relaunch replaying it, a double tap in BarVelo, its outbox
    /// resending after Grepp was killed — is one set, not two.
    private var receivedVelocity: ReceivedVelocity {
        get {
            defaults.data(forKey: receivedVelocityKey)
                .flatMap { try? JSONDecoder().decode(ReceivedVelocity.self, from: $0) } ?? ReceivedVelocity()
        }
        set { SafeDefaults.store(newValue, forKey: receivedVelocityKey, in: defaults) }
    }

    /// Take a `grepp://velocity` handoff: open the Log tab with the set. The
    /// Log tab rides the speeds on the set they're landed as, and at Finish
    /// numbers them as the day's nth set of the lift and queues them for
    /// velocity.md (`enqueueVelocity`); a set it can't take is queued at once,
    /// unnumbered.
    func receiveVelocity(_ set: VelocitySet) {
        var seen = receivedVelocity
        guard seen.take(set) else { selectedTab = 0; return }
        receivedVelocity = seen
        velocityRequest = set
        selectedTab = 0
        // The update note lasts until a link that reads in full replaces it.
        status = set.status(after: status)
    }

    /// The velocity.md lines waiting to be written to the file at `dest`,
    /// kept per destination like the log's own queue, and persisted so a
    /// relaunch doesn't lose them.
    private func velocityOutbox(for dest: FileDestination) -> VelocityOutbox {
        defaults.data(forKey: dest.key(.outbox))
            .flatMap { try? JSONDecoder().decode(VelocityOutbox.self, from: $0) } ?? VelocityOutbox()
    }
    private func setVelocityOutbox(_ box: VelocityOutbox, for dest: FileDestination) {
        SafeDefaults.store(box, forKey: dest.key(.outbox), in: defaults)
    }
    /// The outbox's write in flight, so a save that wants the store waits for
    /// it rather than being refused as "still syncing".
    private var velocityFlush: Task<Void, Never>?

    /// Measured sets for velocity.md. Queued first, always, and written as
    /// soon as the store is free; never a reason for anything else to fail.
    func enqueueVelocity(_ sets: [VelocitySet]) {
        guard !sets.isEmpty else { return }
        let dest = velocityDestination
        var box = velocityOutbox(for: dest)
        box.add(sets)
        setVelocityOutbox(box, for: dest)
        flushVelocityOutbox()
    }

    /// Write everything waiting in the outbox to velocity.md in one update, and
    /// drop what it carried only once it's in. Busy, offline or failed, the
    /// lines stay for the next try: after the next save or load that reaches
    /// the backend, or the app's return to the front.
    func flushVelocityOutbox() {
        // The file the lines were queued for, kept across the writes: lines
        // queued for one velocity.md never land in another.
        let dest = velocityDestination
        guard velocityFlush == nil, !isBusy, !needsSetup, !velocityOutbox(for: dest).isEmpty else { return }
        velocityFlush = Task {
            // Again while lines were added during a write that went through.
            while !isBusy, case let batch = velocityOutbox(for: dest), !batch.isEmpty {
                guard await write(.velocity, to: dest, merging: true, { batch.appending(to: $0) }) == .pushed else { break }
                var box = velocityOutbox(for: dest)
                box.remove(delivered: batch)
                setVelocityOutbox(box, for: dest)
            }
            velocityFlush = nil
        }
    }

    /// The same, once whatever holds the store now has let go of it.
    private func flushVelocityOutboxSoon() {
        Task { flushVelocityOutbox() }
    }

    private func waitForVelocityFlush() async {
        if let velocityFlush { await velocityFlush.value }
    }

    /// The outcome of a `commit`, so callers don't have to sniff `status` text.
    /// `conflict`: a brief save from an editor refused because the file
    /// changed since the editor opened (see `save(_:to:base:)`).
    enum CommitResult { case pushed, queued, failed, conflict }

    /// The four files that make up the coach's standing brief. One identity for
    /// each, so a screen can read, edit and save either without special-casing.
    enum BriefFile: String, CaseIterable, Identifiable {
        case coaching, goals, program, research, velocity
        var id: String { rawValue }

        /// The files the brief screen edits. velocity.md is a measurement log
        /// that BarVelo writes, not something the lifter types.
        static var editable: [BriefFile] { allCases.filter { $0 != .velocity } }

        var title: String {
            switch self {
            case .coaching: return "How I train"
            case .goals: return "What I'm working toward"
            case .program: return "The programme I'm running"
            case .research: return "What the evidence says"
            case .velocity: return "Bar velocity"
            }
        }

        var hint: String {
            switch self {
            case .coaching:
                return "Philosophy, preferences, the shape of your week, injuries to work around."
            case .goals:
                return "Targets and dates. The coach programmes backwards from these."
            case .program:
                return "Days under ## headings, one lift per bullet with its set scheme, no loads. Ask the coach to write one."
            case .research:
                return "One finding per line, tagged [R1], [R2]… The coach cites the tags. Easier to fill from Coach: hand it a paper."
            case .velocity:
                return "One line per set measured with BarVelo: the day, the lift, which set, the set as logged, mean concentric velocity per rep, the loss, and, when known, reps left (left N or fail), BarVelo's estimates and how the camera was calibrated."
            }
        }
    }

    func path(for file: BriefFile) -> String {
        switch file {
        case .coaching: return coachingPath
        case .goals: return goalsPath
        case .research: return researchPath
        case .program: return programPath
        case .velocity: return velocityPath
        }
    }

    func text(for file: BriefFile) -> String {
        switch file {
        case .coaching: return brief.coaching
        case .goals: return brief.goals
        case .research: return brief.research
        case .program: return brief.program
        case .velocity: return brief.velocity
        }
    }

    private enum StoreError: LocalizedError {
        case unsafeMerge
        /// The file couldn't be found, but this phone holds a copy with history
        /// in it: creating a new file would leave that history behind.
        case missingRemote(String, Int)
        /// Lines the parser can't read. A save rewrites the file from what was
        /// parsed, so writing now would delete them.
        case unreadable([(number: Int, text: String)])
        var errorDescription: String? {
            switch self {
            case .unsafeMerge:
                return "Aborted: couldn't parse the remote file safely."
            case .missingRemote(let path, let count):
                return "No file at \(path), but this phone has \(count) \(count == 1 ? "session" : "sessions") from it. Check the path and branch (or wait for iCloud to sync) before saving."
            case .unreadable(let lines):
                let shown = lines.prefix(3).map { "line \($0.number): \($0.text)" }.joined(separator: "; ")
                return "Not saved: the file has \(lines.count) \(lines.count == 1 ? "line" : "lines") the app can't read and would lose — \(shown). Fix them in the file first."
            }
        }
    }

    // What the phone keeps about each file — the log's cache and queue, each
    // brief file's cache, the velocity lines waiting — is keyed by the file's
    // full destination: backend, repo, branch and path (`FileDestination`).
    // Pointing at another repo, branch, path or backend must not judge that
    // file by this one's history, or replay this one's writes into it.

    /// Where a file at `filePath` is, as Settings has it right now. An
    /// operation takes this once and keeps it across its awaits.
    func destination(for filePath: String) -> FileDestination {
        switch storage {
        case .github: return .github(owner: owner, repo: repo, branch: branch, path: filePath)
        case .icloud: return .icloud(path: filePath)
        // The account signed in now: another account's file is another file.
        case .drive: return .drive(account: GoogleDrive.shared.account ?? "", path: filePath)
        }
    }

    func destination(for file: BriefFile) -> FileDestination { destination(for: path(for: file)) }

    /// The log, as Settings has it now.
    var logDestination: FileDestination { destination(for: path) }

    /// The destination the queue and sessions in memory were read for.
    private var loadedDestination: FileDestination?
    private var velocityDestination: FileDestination { destination(for: .velocity) }

    /// Before keys named the destination they named only the backend and, for
    /// the log, branch and path. The iCloud log's keys say all of where they
    /// belong and move once to the new keys. The rest — any GitHub key, which
    /// never named the repo; the brief caches and velocity outbox, which never
    /// named a path — stay under their old keys, never replayed anywhere,
    /// until the lifter assigns them (`assignLegacy`) or discards them. See
    /// `LegacyStorageKeys`.
    private let storageKeysMigratedKey = "storage_keys_v3"
    private func migrateLegacyStorageKeys() {
        guard !defaults.bool(forKey: storageKeysMigratedKey) else { return }
        let keys = Array(defaults.dictionaryRepresentation().keys)
        for (from, to) in LegacyStorageKeys.automaticMigrations(existing: keys) {
            if defaults.object(forKey: to) == nil, let value = defaults.object(forKey: from) {
                defaults.set(value, forKey: to)
            }
            defaults.removeObject(forKey: from)
        }
        // Caches alone are worth nothing to recover — a load fetches them
        // again — and shown under a guessed repo they'd be another file's
        // history. With nothing queued among them, they go.
        // Queues and outboxes are never dropped here, even ones that look
        // empty or don't read: only the lifter discards those.
        let left = LegacyStorageKeys.unassigned(existing: keys)
        if !left.contains(where: isRecoverable) {
            for legacy in left where !Self.holdsWrites(legacy) { defaults.removeObject(forKey: legacy.key) }
        }
        defaults.set(true, forKey: storageKeysMigratedKey)
    }

    /// A queue or an outbox, as opposed to a cache.
    private static func holdsWrites(_ legacy: LegacyStorageKeys.Legacy) -> Bool {
        switch legacy.content {
        case .log(_, _, let queue): return queue
        case .velocityOutbox: return true
        case .brief: return false
        }
    }

    /// A queue or an outbox: something written that hasn't landed.
    private func isRecoverable(_ legacy: LegacyStorageKeys.Legacy) -> Bool {
        switch legacy.content {
        case .log(_, _, let queue): return queue && !(legacyQueue(legacy.key).isEmpty)
        case .velocityOutbox: return !(SafeDefaults.load(VelocityOutbox.self, forKey: legacy.key, in: defaults)?.isEmpty ?? true)
        case .brief: return false
        }
    }

    private func legacyQueue(_ key: String) -> [PendingWrite] {
        SafeDefaults.load([PendingWrite].self, forKey: key, in: defaults) ?? []
    }

    /// What's left from before this build that doesn't say where it belongs,
    /// for Settings to offer: assign to the repo set now, or discard.
    struct LegacySummary: Equatable {
        var queuedWrites: Int
        var velocityLines: Int
        /// GitHub entries among it, which need a repo to go to.
        var needsRepo: Bool
        /// Branch and path of each queue, as it was kept: `main:training.md`.
        var places: [String]
    }

    var legacySummary: LegacySummary? {
        let left = LegacyStorageKeys.unassigned(existing: Array(defaults.dictionaryRepresentation().keys))
        guard left.contains(where: isRecoverable) else { return nil }
        var summary = LegacySummary(queuedWrites: 0, velocityLines: 0, needsRepo: false, places: [])
        for legacy in left {
            switch legacy.content {
            case .log(let branch, let path, true):
                let n = legacyQueue(legacy.key).count
                guard n > 0 else { continue }
                summary.queuedWrites += n
                summary.places.append(legacy.backend == .github ? "\(branch):\(path)" : "iCloud \(path)")
                if legacy.backend == .github { summary.needsRepo = true }
            case .velocityOutbox:
                let n = SafeDefaults.load(VelocityOutbox.self, forKey: legacy.key, in: defaults)?.count ?? 0
                summary.velocityLines += n
                if n > 0, legacy.backend == .github { summary.needsRepo = true }
            default: continue
            }
        }
        return summary
    }

    /// Give the old entries the repo set in Settings now (and, for brief
    /// caches and velocity lines, the paths set now): queued writes join the
    /// front of that file's queue, older as they are, and act only where the
    /// log hasn't changed under them since; velocity lines join its
    /// outbox; caches fill only where none is kept. Then they sync like any
    /// other. False, with nothing moved, when GitHub entries have no repo to go to.
    @discardableResult
    func assignLegacy() -> Bool {
        let left = LegacyStorageKeys.unassigned(existing: Array(defaults.dictionaryRepresentation().keys))
        let briefPaths = Dictionary(uniqueKeysWithValues: BriefFile.allCases.map { ($0.rawValue, path(for: $0)) })
        func target(_ legacy: LegacyStorageKeys.Legacy) -> String? {
            LegacyStorageKeys.newKey(for: legacy, owner: owner, repo: repo, branch: branch,
                                     briefPaths: briefPaths, velocityPath: velocityPath)
        }
        guard !left.contains(where: { isRecoverable($0) && target($0) == nil }) else { return false }
        for legacy in left {
            guard let to = target(legacy) else {
                // Nowhere to go: a cache can go, a queue stays for a later try.
                if !Self.holdsWrites(legacy) { defaults.removeObject(forKey: legacy.key) }
                continue
            }
            switch legacy.content {
            case .log(_, _, true):
                // A queue that doesn't read is kept as it is, not merged as empty.
                guard let old = SafeDefaults.load([PendingWrite].self, forKey: legacy.key, in: defaults) else { continue }
                let current = SafeDefaults.load([PendingWrite].self, forKey: to, in: defaults) ?? []
                let ids = Set(current.map(\.id))
                // Newer changes may have landed since these were queued: they
                // replay only where the log is still as they found it.
                let assigned = old.filter { !ids.contains($0.id) }.map { w -> PendingWrite in
                    var w = w; w.cautious = true; return w
                }
                guard SafeDefaults.store(assigned + current, forKey: to, in: defaults) else { continue }
            case .velocityOutbox:
                var box = SafeDefaults.load(VelocityOutbox.self, forKey: to, in: defaults) ?? VelocityOutbox()
                guard let old = SafeDefaults.load(VelocityOutbox.self, forKey: legacy.key, in: defaults) else { continue }
                box.add(old.entries.map(\.set))
                guard SafeDefaults.store(box, forKey: to, in: defaults) else { continue }
            case .log(_, _, false), .brief:
                if defaults.object(forKey: to) == nil, let value = defaults.object(forKey: legacy.key) {
                    defaults.set(value, forKey: to)
                }
            }
            defaults.removeObject(forKey: legacy.key)
        }
        objectWillChange.send()
        reloadFromCache()
        Task { await load(); flushVelocityOutbox() }
        return true
    }

    /// Throw the old entries away: queued writes and velocity lines that
    /// never landed are gone with them.
    func discardLegacy() {
        for legacy in LegacyStorageKeys.unassigned(existing: Array(defaults.dictionaryRepresentation().keys)) {
            defaults.removeObject(forKey: legacy.key)
        }
        objectWillChange.send()
    }

    /// Changes or velocity lines queued for a file Settings no longer points
    /// at — a branch, path, repo or backend changed while they waited. They
    /// sync by themselves if Settings points back; otherwise they wait here
    /// for the lifter to send them to the current file or let them go.
    struct Stranded: Identifiable, Equatable {
        var id: String { key }
        let key: String
        let destination: FileDestination
        let kind: FileDestination.Kind
        let count: Int
    }

    var stranded: [Stranded] {
        let current = [logDestination.key(.pending), velocityDestination.key(.outbox)]
        return defaults.dictionaryRepresentation().keys.sorted().compactMap { key -> Stranded? in
            guard !current.contains(key), let (dest, kind) = FileDestination.parse(key: key) else { return nil }
            let count: Int
            switch kind {
            case .pending: count = SafeDefaults.load([PendingWrite].self, forKey: key, in: defaults)?.count ?? 0
            case .outbox: count = SafeDefaults.load(VelocityOutbox.self, forKey: key, in: defaults)?.count ?? 0
            case .log, .brief: return nil
            }
            return count > 0 ? Stranded(key: key, destination: dest, kind: kind, count: count) : nil
        }
    }

    /// Hand stranded entries to the file Settings points at now. Changes
    /// join the front of its queue and, like assigned legacy writes, act only
    /// where the log hasn't changed under them; velocity lines join its outbox.
    func sendStranded(_ item: Stranded) {
        switch item.kind {
        case .pending:
            guard let old = SafeDefaults.load([PendingWrite].self, forKey: item.key, in: defaults) else { return }
            let dest = logDestination
            let current = loadPending(for: dest)
            let ids = Set(current.map(\.id))
            let moved = old.filter { !ids.contains($0.id) }.map { w -> PendingWrite in var w = w; w.cautious = true; return w }
            guard SafeDefaults.store(moved + current, forKey: dest.key(.pending), in: defaults) else { return }
        case .outbox:
            guard let old = SafeDefaults.load(VelocityOutbox.self, forKey: item.key, in: defaults) else { return }
            let dest = velocityDestination
            var box = velocityOutbox(for: dest)
            box.add(old.entries.map(\.set))
            guard SafeDefaults.store(box, forKey: dest.key(.outbox), in: defaults) else { return }
        case .log, .brief:
            return
        }
        defaults.removeObject(forKey: item.key)
        objectWillChange.send()
        reloadFromCache()
        Task { await load(); flushVelocityOutbox() }
    }

    func discardStranded(_ item: Stranded) {
        defaults.removeObject(forKey: item.key)
        objectWillChange.send()
    }

    private let draftKey = "session_draft"
    private let velocityRequestKey = "velocity_request"
    private let receivedVelocityKey = "velocity_received"
    private let plansKey = "plan_records"
    private let sessionStartsKey = "session_starts"
    private let sessionEndsKey = "session_ends"
    private let stravaPostsKey = "strava_posts"
    private let healthWorkoutsKey = "health_workouts"
    private var defaults: UserDefaults { .standard }

    /// The exercise being logged right now, persisted so a kill mid-session
    /// costs nothing. Nil when there's nothing worth keeping.
    @Published private(set) var draft: SessionDraft?
    /// Bumped when the draft was changed from outside the Log screen (the
    /// lock-screen button), so the screen knows to take it back in.
    @Published private(set) var draftRevision = 0

    /// What Coach prescribed and what became of it, so the next answer can
    /// start from the session as lifted rather than as written.
    @Published private(set) var plans: [PlanRecord] = []

    init() {
        migrateLegacyStorageKeys()
        draft = loadDraft()
        // A handoff the Log tab hadn't taken yet when the app was killed.
        velocityRequest = defaults.data(forKey: velocityRequestKey)
            .flatMap { try? JSONDecoder().decode(VelocitySet.self, from: $0) }
        plans = loadPlans()
        stravaPosts = defaults.data(forKey: stravaPostsKey)
            .flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
        healthWorkouts = defaults.data(forKey: healthWorkoutsKey)
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        reloadFromCache()
    }

    /// The current backend's queue, brief and log as this phone last had
    /// them. On launch, and on a storage switch: the queue is per backend,
    /// and the one in memory must not be replayed into the other.
    private func reloadFromCache() {
        let dest = logDestination
        loadedDestination = dest
        pending = loadPending(for: dest)
        brief = CoachContext.Brief(coaching: cachedBrief(.coaching),
                                   goals: cachedBrief(.goals),
                                   research: cachedBrief(.research),
                                   program: cachedBrief(.program),
                                   velocity: cachedBrief(.velocity))
        // Show cached content + any queued writes immediately, before the network load.
        sessions = WorkoutParser.applying(pending, to: cachedSessions(for: dest))
    }

    /// A brief file's cached text at its current destination; empty when the
    /// path is shared with the log or another file, which it is not read as.
    private func cachedBrief(_ file: BriefFile) -> String {
        guard collision(for: file) == nil else { return "" }
        return defaults.string(forKey: destination(for: file).key(.brief)) ?? ""
    }

    // MARK: - Path collisions

    /// What else uses `file`'s path — "the log" or another brief file's
    /// title — or nil. Such a file is neither read nor written: saved, it
    /// would replace the log or the other file whole.
    func collision(for file: BriefFile) -> String? {
        pathCollisions()[file.rawValue]
    }

    /// The same, for the file at `dest` — where a write in flight took it to
    /// be — against where everything else is now.
    private func collision(for file: BriefFile, at dest: FileDestination) -> String? {
        pathCollisions(file: file, at: dest)[file.rawValue]
    }

    /// The log's path is also a brief file's: named here for Settings.
    var logPathCollision: String? { pathCollisions()["log"] }

    private func pathCollisions(file moved: BriefFile? = nil, at dest: FileDestination? = nil) -> [String: String] {
        var named: [(name: String, destination: FileDestination)] = [("log", logDestination)]
        for file in BriefFile.allCases {
            named.append((file.rawValue, file == moved ? (dest ?? destination(for: file)) : destination(for: file)))
        }
        return FilePaths.collisions(named).mapValues { other in
            other == "log" ? "the log (\(path))" : (BriefFile(rawValue: other)?.title ?? other)
        }
    }

    func saveToken() {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        token = trimmed
        if trimmed.isEmpty { Keychain.delete(account: "token") }
        else { Keychain.set(trimmed, account: "token") }
    }

    /// Store (or clear) the Claude API key. Mirrors `saveToken`.
    func saveAnthropicKey() {
        let trimmed = anthropicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        anthropicKey = trimmed
        CoachCredentials.store(trimmed)
    }

    /// The backend for one file, wherever the log lives. The brief files sit
    /// beside the log, so they take the same backend with their own path.
    func backend(for dest: FileDestination) -> any LogBackend {
        switch dest.backend {
        case .github: return GitHubService(owner: dest.owner, repo: dest.repo, path: dest.path, branch: dest.branch, token: token)
        case .icloud: return ICloudBackend(path: dest.path)
        case .drive: return GoogleDriveBackend(account: dest.owner, path: dest.path)
        }
    }

    /// Overwrite one of the brief files — hand-edited, or written by the coach in
    /// an interview.
    ///
    /// A whole-file replace of that one path and nothing else: it never touches the
    /// log or the other brief file, and git history means a bad write is a revert
    /// away. Unlike a workout it isn't queued when offline — you're sitting there
    /// looking at it, so a plain failure you can retry beats a silent queue.
    ///
    /// With a `base` — what an editor showed when it opened — the save is
    /// refused as `.conflict` when the file no longer holds that text, or no
    /// longer lives where it did: someone else wrote it meanwhile, and
    /// replacing it would lose their edit without a word. The fresh text is
    /// then in `text(for:)`, and a new `snapshot(for:)` taken from it lets the
    /// lifter save over it knowingly.
    @discardableResult
    func save(_ text: String, to file: BriefFile, base: BriefSnapshot? = nil) async -> CommitResult {
        let dest = destination(for: file)   // taken before any await
        await waitForVelocityFlush()
        return await write(file, to: dest, merging: false, base: base) { _ in text }
    }

    /// What a brief editor started from: the file's place and its text then.
    struct BriefSnapshot: Equatable {
        var destination: FileDestination
        var text: String
    }

    func snapshot(for file: BriefFile) -> BriefSnapshot {
        BriefSnapshot(destination: destination(for: file), text: text(for: file))
    }

    /// The base for "save mine over it": the file as it is now, but only
    /// while it is still the file the draft was made from. Nil once its path,
    /// branch, repo or backend changed: a draft of one file is never written
    /// over another the lifter hasn't seen.
    func overwriteBase(for file: BriefFile, editing old: BriefSnapshot?) -> BriefSnapshot? {
        let now = snapshot(for: file)
        guard let old, old.destination == now.destination else { return nil }
        return now
    }

    /// Same text but for trailing whitespace, which a save normalises.
    private static func sameBrief(_ a: String, _ b: String) -> Bool {
        let trim = { (s: String) in
            String(s.reversed().drop(while: { $0.isWhitespace }).reversed())
        }
        return trim(a) == trim(b)
    }

    /// Change one brief file by merging into what it holds *now*: fetch it,
    /// apply `change` to that content, and write with that version. For an
    /// edit that adds to a file (setup answers, a note, a target) rather than
    /// replacing it — the copy in memory may not be loaded yet, or may be a
    /// cached one from before another device wrote. When the file can't be
    /// read the write doesn't happen: a failure beats writing over it blind.
    @discardableResult
    func update(_ file: BriefFile, _ change: (String) -> String) async -> CommitResult {
        let dest = destination(for: file)   // taken before any await
        await waitForVelocityFlush()
        return await write(file, to: dest, merging: true, change)
    }

    /// The one write path for brief files, to the destination the caller took
    /// before its first await. `merging` retries on a version conflict,
    /// re-reading first — safe only because `make` is applied to the fresh
    /// content; a plain replace is refused instead.
    private func write(_ file: BriefFile, to dest: FileDestination, merging: Bool, base: BriefSnapshot? = nil,
                       _ make: (String) -> String) async -> CommitResult {
        guard !isBusy else { briefStatus = "Still syncing — try again in a moment."; return .failed }
        let path = dest.path
        guard !path.isEmpty else {
            briefStatus = "No \(file.rawValue) file set — add a path in Settings."
            return .failed
        }
        guard dest.isValid else {
            briefStatus = "Not saved: \(self.path(for: file)) leads outside the log's folder. Give it a path inside it in Settings."
            return .failed
        }
        if let other = collision(for: file, at: dest) {
            briefStatus = "Not saved: \(path) is also \(other). Give each file its own path in Settings."
            return .failed
        }
        if let base, base.destination != dest {
            briefStatus = "Not saved: \(file.rawValue) now points at \(path), not \(base.destination.path) where you started editing. Reopen it to edit that file."
            return .conflict
        }

        isBusy = true; briefStatus = "Saving \(path)…"
        defer { isBusy = false }

        let remote = backend(for: dest)
        do {
            var content = ""
            for attempt in 1...(merging ? 3 : 1) {
                // Fetch first for the version: nil creates the file, a stale one is refused.
                let existing = try await remote.fetch()
                if let base, !Self.sameBrief(existing?.content ?? "", base.text) {
                    // Changed since the editor opened: take in what's there and ask.
                    let fresh = existing?.content ?? ""
                    defaults.set(fresh, forKey: dest.key(.brief))
                    if dest == destination(for: file) { setBrief(file, fresh) }
                    briefStatus = "\(path) changed since you started editing — on another device, or by the coach. Nothing was saved."
                    return .conflict
                }
                let text = make(existing?.content ?? "")
                content = text.hasSuffix("\n") ? text : text + "\n"
                if merging, let existing, existing.content == content { break }   // nothing to add
                do {
                    _ = try await remote.put(content: content, version: existing?.version, message: "Update \(path) from Grepp")
                    break
                } catch let error where merging && attempt < 3 && Self.isConflict(error) {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                }
            }
            defaults.set(content, forKey: dest.key(.brief))
            // Settings may point the file elsewhere by now: the brief in
            // memory is the current file's, and this one no longer is.
            if dest == destination(for: file) { setBrief(file, content) }
            briefStatus = "Saved \(path) ✓"
            return .pushed
        } catch let error where base != nil && Self.isConflict(error) {
            // Written elsewhere between this read and this write.
            briefStatus = "\(path) changed while saving — on another device, or by the coach. Nothing was saved."
            return .conflict
        } catch is URLError {
            briefStatus = "Offline — couldn't save \(path). Try again when you have signal."
            return .failed
        } catch {
            briefStatus = error.localizedDescription
            return .failed
        }
    }

    /// Written by someone else between the read and the write: a GitHub 409,
    /// or a 422 about the file's sha (a create over a file the read didn't
    /// see yet), or a newer file in iCloud. A 422 about anything else (a path
    /// GitHub won't take, a protected branch) won't clear on a retry and
    /// keeps its own message.
    static func isConflict(_ error: Error) -> Bool {
        if case GitHubService.GitHubError.badResponse(let code, let body) = error {
            return code == 409 || (code == 422 && body.lowercased().contains("sha"))
        }
        return (error as? ICloudBackend.ICloudError) == .stale || (error as? GoogleDrive.DriveError) == .stale
    }

    /// Keep a note from the coach: coaching.md with the note appended under the
    /// coach's heading, pushed like any other brief edit.
    func remember(_ note: String) async -> CommitResult {
        await update(.coaching) { CoachContext.appendingNote(note, to: $0) }
    }

    /// Keep evidence the coach has written: research.md with the entries added
    /// and numbered, pushed like any other brief edit.
    func addResearch(_ entries: String) async -> CommitResult {
        await update(.research) { CoachContext.appendingResearch(entries, to: $0) }
    }

    /// The evidence brief, parsed.
    var evidence: [CoachContext.ResearchEntry] { CoachContext.parseResearch(brief.research) }

    /// The programme on file, parsed.
    var programme: Programme { Programme.parse(brief.program) }

    /// The targets in the goals file, for lifts the log knows.
    var targets: [Target] { Targets.parse(brief.goals, lifts: knownExercises) }

    /// Add one target line to the goals file, under a heading when the file
    /// is empty. The rest of the file is kept as written.
    func addTarget(_ line: String) async -> CommitResult {
        await update(.goals) { goals in
            let current = goals.trimmingCharacters(in: .whitespacesAndNewlines)
            return current.isEmpty ? "# Goals\n\n\(line)\n" : current + "\n" + line + "\n"
        }
    }

    private func setBrief(_ file: BriefFile, _ content: String) {
        switch file {
        case .coaching: brief.coaching = content
        case .goals: brief.goals = content
        case .research: brief.research = content
        case .program: brief.program = content
        case .velocity: brief.velocity = content
        }
    }

    /// Refresh the brief files. Deliberately cannot fail the load: they're
    /// optional, a 404 just means the file isn't there, and anything else leaves the
    /// cached copy in place — a hiccup fetching your notes must never cost you the
    /// training history.
    private func loadBrief() async {
        for file in BriefFile.allCases {
            // Taken before the fetch: the path may be edited while it's out.
            let dest = destination(for: file)
            guard let content = await companion(file, at: dest) else { continue }
            if dest == destination(for: file) { setBrief(file, content) }
        }
    }

    /// One companion file from the same repo and branch as the log. Returns nil for
    /// "couldn't reach it, keep what you had"; an empty string means "there is no such
    /// file", which is a real answer and clears any stale cache. A path shared
    /// with the log or another file is not read as this one.
    private func companion(_ brief: BriefFile, at dest: FileDestination) async -> String? {
        guard dest.isValid, collision(for: brief, at: dest) == nil else { return "" }
        let file = backend(for: dest)
        do {
            // fetch() answers nil for a 404 — the file simply isn't there, which is a
            // real answer and clears any stale cache. `try?` can't express that: it
            // flattens, so a dead connection would read as "no such file" and quietly
            // blank the brief.
            let content = try await file.fetch()?.content ?? ""
            defaults.set(content, forKey: dest.key(.brief))
            return content
        } catch {
            return nil   // couldn't reach it — keep whatever we had
        }
    }

    /// Unique exercise names seen in history, for the picker (most recent first).
    var knownExercises: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for session in sessions.sorted(by: { $0.date > $1.date }) {
            for ex in session.exercises where !seen.contains(ex.name.lowercased()) {
                seen.insert(ex.name.lowercased())
                result.append(ex.name)
            }
        }
        return result
    }

    /// Hand the home screen widget the latest session and what's loaded to
    /// lift next. Only when it changed: a reload per parse would be noise, and
    /// sessions re-parse on every load. Reloads are coalesced — a set landing
    /// every minute would otherwise ask for a reload every minute, and the
    /// system rations those — and `force` skips both the change check and the
    /// wait, for the moment the app leaves the screen: whatever was rationed
    /// or dropped earlier, the widget gets the final state then.
    private func publishWidgetSnapshot(force: Bool = false, reload: Bool = false) {
        let last = sessions.max(by: { $0.date < $1.date })
        let lines = last?.exercises.map {
            WidgetSnapshot.Line(name: $0.name, sets: $0.sets.map(\.token).joined(separator: " "))
        } ?? []

        // The plan in the Log tab: the lift in the fields when Coach set it,
        // with how much of it has landed, then the queue behind it.
        var plan: [WidgetSnapshot.Line] = []
        if let d = draft {
            if !d.name.isEmpty, let sets = d.plan, !sets.isEmpty {
                var tokens = sets.map(\.token).joined(separator: " ")
                if !d.sets.isEmpty { tokens += " · \(d.sets.count) done" }
                plan.append(WidgetSnapshot.Line(name: d.name, sets: tokens))
            }
            plan += d.queue.map {
                WidgetSnapshot.Line(name: $0.name, sets: $0.sets.map(\.token).joined(separator: " "))
            }
        }

        // What the widget's add-set button lands: the lift in the fields and
        // the set "same again" would put down, today only.
        var addSet: WidgetSnapshot.Line?
        if let d = draft, !d.name.isEmpty, let set = d.sameAgainSet, Calendar.current.isDateInToday(d.date) {
            addSet = WidgetSnapshot.Line(name: d.name, sets: set.token)
        }

        let snapshot = (last == nil && plan.isEmpty && addSet == nil) ? nil
            : WidgetSnapshot(day: last?.dateString ?? "", lines: lines, plan: plan,
                             addSet: addSet, addSetDay: addSet == nil ? nil : draft.map { Session.dateFormatter.string(from: $0.date) })
        guard force || snapshot != WidgetSnapshot.load() else { return }
        WidgetSnapshot.save(snapshot)
        if force {
            // On the way out, reload only if one is owed: a coalesced reload
            // still pending, or a snapshot the widget hasn't been shown. A
            // reload from the background counts against the system's daily
            // ration; twenty screen locks a session must not spend it.
            guard reload || widgetReload != nil || snapshot != lastReloaded else { return }
            widgetReload?.cancel(); widgetReload = nil
            lastReloaded = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        } else {
            widgetReload?.cancel()
            widgetReload = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                lastReloaded = snapshot
                widgetReload = nil
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
            }
        }
    }
    private var widgetReload: Task<Void, Never>?
    private var lastReloaded: WidgetSnapshot?

    /// The app is leaving the screen: make sure the widget has what it shows.
    /// `reload` asks for a redraw whatever was asked before — for a widget
    /// known to show something stale.
    func refreshWidget(reload: Bool = false) {
        // One reload at most: each from the background spends the widget's
        // daily ration.
        publishWidgetSnapshot(force: true, reload: reload)
    }

    // MARK: - Load

    /// The load in flight, so a second caller — the storage picker, a
    /// pull-to-refresh — waits for it rather than being dropped.
    private var loadTask: Task<Void, Never>?

    func load() async {
        // A loop, not an if: two callers waiting on the same load both wake,
        // and only the first may start the next one. Main actor, so nothing
        // runs between this check and `loadTask` being set below.
        while let running = loadTask { await running.value }
        await waitForVelocityFlush()
        guard !isBusy, !needsSetup else { return }   // don't overlap with an in-flight save
        followLocation()
        // The task clears itself, so every waiter wakes to it gone.
        let task = Task {
            await performLoad()
            loadTask = nil
        }
        loadTask = task
        await task.value
    }

    /// Can't reach the backend, or iCloud isn't there: the queue and the cache
    /// carry on, and the lift is not lost.
    /// A log still downloading from iCloud counts too: the write waits in the
    /// queue rather than start a second file.
    private func isOffline(_ error: Error) -> Bool {
        let icloud = error as? ICloudBackend.ICloudError
        return error is URLError || icloud == .unavailable || icloud == .notReady
    }

    /// The last load didn't reach the file — offline, or no token yet
    /// because the phone was locked when the app was woken.
    private var loadFailed = false

    /// Back on screen: sync what's waiting, and retry a load that didn't
    /// land. A clean load with nothing queued isn't repeated every time.
    func resume() async {
        flushVelocityOutbox()
        // A load already running (the launch one) is this one.
        guard loadTask == nil, !pending.isEmpty || loadFailed else { return }
        await load()
    }

    private func performLoad() async {
        // The file this load is for, kept across its awaits.
        guard let dest = loadedDestination else { return }
        isBusy = true; status = "Loading…"
        loadFailed = true
        defer { isBusy = false }
        do {
            let state = try await backend(for: dest).fetch()
            if let state { cacheContent(state.content, for: dest) }
            else if cachedSessions(for: dest).isEmpty { cacheContent("", for: dest) }
            // The storage was switched while this was out: what came back is
            // cached for its own file, and the screen stays on the one it shows.
            guard loadedDestination == dest else { return }
            if let state {
                fileSHA = state.version
                // Show queued-but-unsynced writes layered on top of the fresh remote.
                sessions = WorkoutParser.applying(pending, to: WorkoutParser.parse(state.content))
                status = "Loaded \(sessions.count) sessions.\(pendingSuffix)"
                let bad = WorkoutParser.unreadableLines(in: state.content)
                if !bad.isEmpty { status += " \(bad.count) \(bad.count == 1 ? "line" : "lines") couldn't be read; saving is held until they're fixed." }
                if state.heldConflicts > 0 {
                    let n = state.heldConflicts
                    status += " iCloud holds \(n) conflicting \(n == 1 ? "copy" : "copies") of \(dest.path) that couldn't be read; \(n == 1 ? "it is" : "they are") kept, not merged. Open the file in the Files app to resolve."
                }
            } else if !cachedSessions(for: dest).isEmpty {
                // The file is gone but this phone remembers it: a wrong path, a
                // token scoped to another repo, or iCloud still syncing. Show what
                // we have and say so; nothing is written over it.
                fileSHA = nil
                sessions = WorkoutParser.applying(pending, to: cachedSessions(for: dest))
                status = "No file at \(dest.path) — showing this phone's copy. Check the path and branch before saving.\(pendingSuffix)"
            } else {
                fileSHA = nil
                sessions = WorkoutParser.applying(pending, to: [])
                status = "No file yet — first save will create it.\(pendingSuffix)"
            }
            loadFailed = false
            await loadBrief()
            await flushPending(dest)
            flushVelocityOutboxSoon()
        } catch let error where isOffline(error) {
            guard loadedDestination == dest else { return }
            // Offline: fall back to the cache so the app still shows history.
            sessions = WorkoutParser.applying(pending, to: cachedSessions(for: dest))
            if (error as? ICloudBackend.ICloudError) == .notReady {
                status = "iCloud is still downloading \(dest.path) — showing this phone's copy.\(pendingSuffix)"
            } else {
                status = "Offline — showing cached data.\(pendingSuffix)"
            }
        } catch {
            guard loadedDestination == dest else { return }
            status = error.localizedDescription
        }
    }

    // MARK: - Commit

    /// Add/replace an exercise entry by merging it into the CURRENT remote file,
    /// never by overwriting with stale in-memory state. If the network is down the
    /// write is queued locally and applied optimistically, then flushed on reconnect.
    /// `replacing` is the logged line the edit came from, when it came from
    /// one: that line is replaced and no other of the same lift.
    @discardableResult
    func commit(_ entry: ExerciseEntry, on date: Date, replacing line: LineRef? = nil, message: String) async -> CommitResult {
        await perform(PendingWrite(entry: entry, date: date, message: message, replacing: line))
    }

    /// Remove an exercise from a day's session. Same offline-safe path as `commit`.
    /// With a `line`, that line only; a day can have the lift twice.
    @discardableResult
    func delete(exercise name: String, on date: Date, line: LineRef? = nil, message: String) async -> CommitResult {
        let result = await perform(PendingWrite(operation: .delete(name: name), date: date, message: message, target: line))
        // The last lift of a day deleted is the day deleted.
        if result != .failed { dropHealthWorkoutIfDayGone(date) }
        return result
    }

    /// Move one exercise, or a whole day when `name` is nil, to another date.
    /// One write, one commit, same offline-safe path. With a `line`, only it moves.
    @discardableResult
    func move(exercise name: String?, on date: Date, line: LineRef? = nil, to target: Date) async -> CommitResult {
        let from = Session.dateFormatter.string(from: date)
        let to = Session.dateFormatter.string(from: target)
        let message = name.map { "Move \($0) from \(from) to \(to)" } ?? "Move \(from) to \(to)"
        let result = await perform(PendingWrite(operation: .move(name: name, to: target), date: date, message: message,
                                                target: name == nil ? nil : line))
        guard result != .failed else { return result }
        // What the app knows about the day goes with it: the plan verdicts,
        // and for a whole day its clock. The Strava mark does not — the
        // activity there keeps its old date, so the moved day is unposted.
        plans.move(name: name, from: date, to: target)
        savePlans()
        if name == nil {
            var starts = sessionStarts
            if let start = starts.removeValue(forKey: from) { starts[to] = start }
            sessionStarts = starts
            var ends = sessionEnds
            if let end = ends.removeValue(forKey: from) { ends[to] = end }
            sessionEnds = ends
            if stravaPosts.removeValue(forKey: from) != nil {
                SafeDefaults.store(stravaPosts, forKey: stravaPostsKey, in: defaults)
            }
            // The Health workout does go: it's this app's own, so it can be
            // saved again on the new date rather than left on the old one.
            if healthWorkouts[from] != nil {
                Task { await HealthWriter.move(from: date, to: target, store: self) }
            }
        } else {
            dropHealthWorkoutIfDayGone(date)
        }
        return result
    }

    /// Add whole sessions the coach wrote from the lifter's history: one write,
    /// one commit, every lift merged onto its own day.
    ///
    /// Where a day already has one of the lifts (`importCollisions`), the
    /// lifter chooses: `replacing` puts the imported line in place of the
    /// one there; otherwise both are kept, the imported one beside it.
    ///
    /// `seen` is what the preview showed. The log is read fresh first; when
    /// the lifts already on those days are no longer what the lifter chose
    /// over — logged on another device since this phone last read — nothing
    /// is written and the preview, which reads the store, shows the new ones.
    @discardableResult
    func importLog(_ sessions: [Session], replacing: Bool = false,
                   seen: [WorkoutParser.ImportCollision]? = nil) async -> CommitResult {
        if let seen {
            await load()
            guard importCollisions(sessions) == seen else {
                status = "Your log changed since this preview. Check the lifts already on those days, then choose again."
                return .conflict
            }
        }
        let sorted = sessions.sorted { $0.date < $1.date }
        guard let first = sorted.first, let last = sorted.last else { return .failed }
        let span = first.dateString == last.dateString ? first.dateString : "\(first.dateString) to \(last.dateString)"
        let message = "Add \(sorted.count) \(sorted.count == 1 ? "session" : "sessions") (\(span))"
        let operation: PendingWrite.Operation = replacing ? .merge(sessions: sorted) : .importAlongside(sessions: sorted)
        return await perform(PendingWrite(operation: operation, date: last.date, message: message))
    }

    /// The lines an import of `sessions` would meet: lifts the log already has
    /// on those days, as this phone has the log now.
    func importCollisions(_ sessions: [Session]) -> [WorkoutParser.ImportCollision] {
        WorkoutParser.importCollisions(sessions, with: self.sessions)
    }

    /// Push a single change (add/replace, delete or move) via merge-on-remote, or
    /// queue it locally when offline. Shared by `commit`, `delete` and `move`.
    /// The log it goes to is taken once, before the first await, and kept.
    @discardableResult
    private func perform(_ write: PendingWrite) async -> CommitResult {
        // Bar velocity being written is no reason to refuse a lift: it's brief.
        await waitForVelocityFlush()
        guard !isBusy else { status = "Still syncing — try again in a moment."; return .failed }
        followLocation()
        guard let dest = loadedDestination else { return .failed }
        guard dest.isValid else { status = "Not saved: set a file path inside the log's folder in Settings."; return .failed }
        isBusy = true; status = "Saving…"
        defer { isBusy = false }

        let done = dest.backend == .github ? "Pushed ✓" : "Saved ✓"
        // Writes queued while offline go first, in the order they were made:
        // pushing this one ahead of them would let an older queued copy of the
        // same lift land on top of it. This one joins the back of the queue and
        // the queue drains.
        if !loadPending(for: dest).isEmpty {
            enqueue(write, for: dest)
            let flowing = await flushPending(dest)
            showLoaded(dest)
            let left = loadPending(for: dest).count
            if left == 0 { status = done; flushVelocityOutboxSoon(); return .pushed }
            // Paused on an error is not offline: the reason stays on screen.
            if flowing { status = "Offline — saved locally, will sync (\(left) queued)" }
            return .queued
        }

        do {
            let base = try await push(write, to: dest)
            cacheContent(WorkoutParser.serialize(base), for: dest)
            showLoaded(dest)
            status = done
            flushVelocityOutboxSoon()
            return .pushed
        } catch let error where isOffline(error) {
            enqueue(write, for: dest)
            status = "Offline — saved locally, will sync (\(loadPending(for: dest).count) queued)"
            return .queued
        } catch {
            status = error.localizedDescription
            return .failed
        }
    }

    /// Fetch the current remote file, apply one write to it, and push. Retries on
    /// GitHub 409 conflicts (a briefly-stale SHA after a recent write) and 422s
    /// (a create over a file another device created meanwhile): each retry
    /// re-reads and merges onto what is there. Returns the updated sessions on
    /// success; throws `URLError` when offline so the caller can queue.
    private func push(_ write: PendingWrite, to dest: FileDestination) async throws -> [Session] {
        let maxAttempts = 4
        let service = backend(for: dest)
        var lastError: Error?
        for attempt in 1...maxAttempts {
            do {
                let remote = try await service.fetch()
                let cached = cachedSessions(for: dest)
                if remote == nil, !cached.isEmpty {
                    throw StoreError.missingRemote(dest.path, cached.count)
                }
                if let content = remote?.content {
                    let bad = WorkoutParser.unreadableLines(in: content)
                    if !bad.isEmpty { throw StoreError.unreadable(bad) }
                }
                var base = remote.map { WorkoutParser.parse($0.content) } ?? []

                // Safety net: refuse to act on a non-trivial file we couldn't parse.
                // Split on any line break: "\r\n" is one Character in Swift, so
                // splitting on "\n" would see a Windows-made file as one line.
                let existingLines = remote?.content
                    .split(whereSeparator: \.isNewline)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .count ?? 0
                if existingLines > 1 && base.isEmpty { throw StoreError.unsafeMerge }

                WorkoutParser.apply(write, to: &base)

                // The file's own line endings: a Windows-made file stays one.
                let content = WorkoutParser.serialize(base, lineEnding: WorkoutParser.lineEnding(of: remote?.content ?? ""))
                let version = try await service.put(content: content, version: remote?.version, message: write.message)
                if loadedDestination == dest { fileSHA = version }
                return base
            } catch let error as GitHubService.GitHubError {
                if Self.isConflict(error), attempt < maxAttempts {
                    status = "Syncing… (retry \(attempt))"
                    try? await Task.sleep(nanoseconds: 700_000_000)  // 0.7s back-off
                    lastError = error
                    continue
                }
                throw error
            } catch ICloudBackend.ICloudError.stale where attempt < maxAttempts {
                // Another device wrote first: same retry as a GitHub 409.
                status = "Syncing… (retry \(attempt))"
                try? await Task.sleep(nanoseconds: 700_000_000)
                lastError = ICloudBackend.ICloudError.stale
                continue
            } catch GoogleDrive.DriveError.stale where attempt < maxAttempts {
                // Changed since the read, or made by another device meanwhile.
                status = "Syncing… (retry \(attempt))"
                try? await Task.sleep(nanoseconds: 700_000_000)
                lastError = GoogleDrive.DriveError.stale
                continue
            }
        }
        throw lastError ?? StoreError.unsafeMerge
    }

    /// Replay the writes queued for `dest` against its current remote, oldest
    /// first. Stops (keeping the rest queued) as soon as one can't be
    /// delivered — offline again, or a permanent error the user needs to fix
    /// (e.g. a bad token). False when it stopped on such an error, with the
    /// reason in `status`. The queue is read from where it's kept, not from
    /// memory, so it is that file's queue whatever the screen shows meanwhile.
    @discardableResult
    private func flushPending(_ dest: FileDestination) async -> Bool {
        while let write = loadPending(for: dest).first {
            do {
                let base = try await push(write, to: dest)
                cacheContent(WorkoutParser.serialize(base), for: dest)
                // By id: the queue may have changed during the push.
                var queue = loadPending(for: dest)
                queue.removeAll { $0.id == write.id }
                savePending(queue, for: dest)
                showLoaded(dest)
            } catch let error where isOffline(error) {
                return true   // still offline — leave the queue intact
            } catch {
                status = "Sync paused — \(error.localizedDescription)"
                return false
            }
        }
        return true
    }

    private func enqueue(_ write: PendingWrite, for dest: FileDestination) {
        var queue = loadPending(for: dest)
        queue.append(write)
        savePending(queue, for: dest)
        // Optimistically reflect the write in the UI right away.
        showLoaded(dest)
    }

    /// The queue and sessions in memory, from what's kept for `dest` — when
    /// `dest` is still the file on screen.
    private func showLoaded(_ dest: FileDestination) {
        guard loadedDestination == dest else { return }
        pending = loadPending(for: dest)
        sessions = WorkoutParser.applying(pending, to: cachedSessions(for: dest))
    }

    // MARK: - History suggestions

    func lastEntry(for name: String, before date: Date) -> ExerciseEntry? {
        WorkoutParser.lastEntry(for: name, in: sessions, before: date)
    }

    // MARK: - Local persistence (cache + queue)

    private var pendingSuffix: String { pending.isEmpty ? "" : " · \(pending.count) queued offline" }

    /// The repo, branch or path was changed in Settings since the queue was
    /// read: take up the new file's own cache and queue first.
    private func followLocation() {
        if loadedDestination != logDestination { reloadFromCache() }
    }

    private func cacheContent(_ content: String, for dest: FileDestination) {
        defaults.set(content, forKey: dest.key(.log))
    }
    private func cachedSessions(for dest: FileDestination) -> [Session] {
        WorkoutParser.parse(defaults.string(forKey: dest.key(.log)) ?? "")
    }

    // MARK: - Session clock and Strava

    /// When the first set of each day landed, keyed by the log's date, so a
    /// posted session has a length. Kept for a week.
    private var sessionStarts: [String: Date] {
        get { (defaults.data(forKey: sessionStartsKey)).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:] }
        set { SafeDefaults.store(newValue, forKey: sessionStartsKey, in: defaults) }
    }

    /// A set landed under `date`: start that day's clock if it isn't running.
    func noteSetLanded(on date: Date, at time: Date = Date()) {
        let key = Session.dateFormatter.string(from: date)
        // A set after the stop: the session wasn't over after all.
        if sessionEnds[key] != nil { resumeSession(on: date) }
        var starts = sessionStarts
        guard starts[key] == nil else { return }
        starts[key] = time
        let cutoff = time.addingTimeInterval(-7 * 86_400)
        starts = starts.filter { $0.value >= cutoff }
        objectWillChange.send()
        sessionStarts = starts
        sessionEnds = sessionEnds.filter { starts[$0.key] != nil }
    }

    /// Walked into the gym: today's clock starts now, before the first set,
    /// so the warm-up counts. A clock already running is left alone.
    func startSession(at time: Date = Date()) {
        noteSetLanded(on: time, at: time)
    }

    /// A start tapped by mistake. Only while the day has nothing logged: once
    /// a set is down, the clock is that session's length.
    func clearSessionStart(on date: Date) {
        let key = Session.dateFormatter.string(from: date)
        guard !sessions.contains(where: { $0.dateString == key }), draft?.sets.isEmpty ?? true else { return }
        var starts = sessionStarts
        guard starts.removeValue(forKey: key) != nil else { return }
        objectWillChange.send()
        sessionStarts = starts
        var ends = sessionEnds
        ends.removeValue(forKey: key)
        sessionEnds = ends
    }

    func sessionStart(on date: Date) -> Date? {
        sessionStarts[Session.dateFormatter.string(from: date)]
    }

    /// When each day's session was stopped, if it was: the end Strava and
    /// Health are given instead of "now". Pruned with the starts.
    private var sessionEnds: [String: Date] {
        get { (defaults.data(forKey: sessionEndsKey)).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:] }
        set { SafeDefaults.store(newValue, forKey: sessionEndsKey, in: defaults) }
    }

    func sessionEnd(on date: Date) -> Date? {
        sessionEnds[Session.dateFormatter.string(from: date)]
    }

    /// Done for the day: the clock stops here. Health's workout is saved again
    /// to end at the stop rather than at the last lift.
    func stopSession(on date: Date, at time: Date = Date()) {
        let key = Session.dateFormatter.string(from: date)
        guard let start = sessionStarts[key], time > start else { return }
        objectWillChange.send()
        var ends = sessionEnds
        ends[key] = time
        sessionEnds = ends
        if let session = sessions.first(where: { $0.dateString == key }) {
            Task { await HealthWriter.sync(session, store: self) }
        }
    }

    /// Stopped too soon: the clock runs on from the original start.
    func resumeSession(on date: Date) {
        var ends = sessionEnds
        guard ends.removeValue(forKey: Session.dateFormatter.string(from: date)) != nil else { return }
        objectWillChange.send()
        sessionEnds = ends
    }

    /// Strava activity ids for days already posted, keyed by the log's date,
    /// so a session that grows after posting is updated rather than doubled.
    @Published private(set) var stravaPosts: [String: Int] = [:]

    func stravaActivity(on date: Date) -> Int? {
        stravaPosts[Session.dateFormatter.string(from: date)]
    }

    func setStravaActivity(_ id: Int, on date: Date) {
        stravaPosts[Session.dateFormatter.string(from: date)] = id
        SafeDefaults.store(stravaPosts, forKey: stravaPostsKey, in: defaults)
    }

    /// The activity is gone from Strava: the day counts as unposted again.
    func clearStravaActivity(on date: Date) {
        stravaPosts.removeValue(forKey: Session.dateFormatter.string(from: date))
        SafeDefaults.store(stravaPosts, forKey: stravaPostsKey, in: defaults)
    }

    /// Apple Health workout ids for days saved there, keyed by the log's
    /// date, so a day that grows replaces its workout rather than adding one.
    @Published private(set) var healthWorkouts: [String: String] = [:]

    func healthWorkout(on date: Date) -> String? {
        healthWorkouts[Session.dateFormatter.string(from: date)]
    }

    func setHealthWorkout(_ id: String, on date: Date) {
        healthWorkouts[Session.dateFormatter.string(from: date)] = id
        SafeDefaults.store(healthWorkouts, forKey: healthWorkoutsKey, in: defaults)
    }

    func clearHealthWorkout(on date: Date) {
        healthWorkouts.removeValue(forKey: Session.dateFormatter.string(from: date))
        SafeDefaults.store(healthWorkouts, forKey: healthWorkoutsKey, in: defaults)
    }

    /// The log no longer has a day at `date`: its Health workout goes too.
    private func dropHealthWorkoutIfDayGone(_ date: Date) {
        let key = Session.dateFormatter.string(from: date)
        guard healthWorkouts[key] != nil, !sessions.contains(where: { $0.dateString == key }) else { return }
        Task { await HealthWriter.remove(on: date, store: self) }
    }

    /// A prescription was loaded into the Log tab.
    func recordPlan(_ entries: [ExerciseEntry], on date: Date) {
        plans.prescribe(entries, on: date)
        savePlans()
    }

    /// A planned lift was finished under `date`.
    func completePlan(_ entry: ExerciseEntry, on date: Date) {
        plans.complete(entry, on: date)
        savePlans()
    }

    private func savePlans() {
        plans.prune(before: Date().addingTimeInterval(-30 * 86_400))
        SafeDefaults.store(plans, forKey: plansKey, in: defaults)
    }
    private func loadPlans() -> [PlanRecord] {
        guard let data = defaults.data(forKey: plansKey),
              let decoded = try? JSONDecoder().decode([PlanRecord].self, from: data) else { return [] }
        return decoded
    }

    /// The lock-screen button: land the next planned set, or the last one
    /// again, and restart the rest — straight into the persisted draft, since
    /// the Log screen may not exist when the system wakes us for this.
    ///
    /// From the widget, `shown` is what its button showed. The set lands only
    /// when the draft would land exactly that today; otherwise the widget was
    /// drawn from an older state, so nothing changes and the widget is
    /// redrawn from the draft as it is.
    func sameAgain(fromWidget: Bool = false, shown: SameAgainIntent.Shown? = nil) async {
        if fromWidget {
            guard let shown, let d = draft,
                  d.matchesWidgetTap(lift: shown.lift, day: shown.day, set: shown.set) else {
                refreshWidget(reload: true)
                return
            }
        }
        guard var d = draft, let set = d.sameAgainSet else { return }
        // A READY card left on the lock screen for hours is not a rest any
        // more (the Log screen drops one older than half an hour too): a tap
        // on it ends it rather than landing a phantom set. The widget's button
        // names the set it lands, so a press there is meant.
        if !fromWidget, let start = d.restStart, Date().timeIntervalSince(start) > 30 * 60 {
            await RestSignals.syncAndWait(nil)
            return
        }
        d.sets.append(WorkSet(weight: set.weight, added: set.added, reps: set.reps))
        // Measured in BarVelo and landed here: the speeds ride on this set, as
        // a tap in the Log tab would put them, when its load matches.
        d.takeHeldMeasurement()
        d.restStart = Date()
        // Only today's session has a clock: a backfilled day timed from now
        // would post to Strava as today.
        if Calendar.current.isDateInToday(d.date) { noteSetLanded(on: d.date) }
        saveDraft(d)
        // Now, not after the usual two seconds: the app may be suspended the
        // moment the intent returns, and the widget's "N done" with it.
        publishWidgetSnapshot(force: true)
        draftRevision += 1
        // Awaited: the system may suspend the process the moment the intent
        // returns, and the lock screen must have its new clock by then.
        await RestSignals.syncAndWait(d)
    }

    /// The Keychain is sealed while the phone is locked, and the lock-screen
    /// button can be what launches the app: a launch then reads no token and
    /// no key. Read again when the app is in front, and write them back so
    /// they're readable after the first unlock from now on.
    func reloadCredentials() {
        if token.isEmpty, let kept = Keychain.get(account: "token") { token = kept }
        if anthropicKey.isEmpty, let kept = CoachCredentials.stored { anthropicKey = kept }
        if !token.isEmpty { Keychain.set(token, account: "token") }
        if !anthropicKey.isEmpty { CoachCredentials.store(anthropicKey) }
    }

    func saveDraft(_ new: SessionDraft?) {
        draft = new
        // A draft that won't encode keeps the last one that did on disk.
        SafeDefaults.store(new, forKey: draftKey, in: defaults)
        publishWidgetSnapshot()   // the plan on the widget follows the draft
    }
    private func loadDraft() -> SessionDraft? {
        guard let data = defaults.data(forKey: draftKey) else { return nil }
        return try? JSONDecoder().decode(SessionDraft.self, from: data)
    }

    private func savePending(_ queue: [PendingWrite], for dest: FileDestination) {
        SafeDefaults.store(queue, forKey: dest.key(.pending), in: defaults)
    }
    private func loadPending(for dest: FileDestination) -> [PendingWrite] {
        guard let data = defaults.data(forKey: dest.key(.pending)),
              let decoded = try? JSONDecoder().decode([PendingWrite].self, from: data) else { return [] }
        return decoded
    }
}
