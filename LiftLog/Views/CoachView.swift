import SwiftUI

/// Ask Claude about your own training. The log goes along with the question, so
/// answers are about *your* squat, not squats in general.
struct CoachView: View {
    @EnvironmentObject var store: Store
    @StateObject private var coach = CoachService()

    @AppStorage(Prefs.coachModel) private var model: CoachModelChoice = .sonnet
    @AppStorage(Prefs.coachShowCost) private var showCost = true
    /// Fable asks once before it's used: it costs twice Opus.
    @AppStorage(Prefs.coachFableOK) private var fableAcknowledged = false
    @State private var askingAboutFable = false
    @State private var modelBeforeFable: CoachModelChoice = .sonnet
    @State private var draft = ""
    @State private var savingGoals = false
    /// The exact text last committed, so a revised file offers Save again rather
    /// than staying stuck on "Saved".
    @AppStorage(Prefs.muscleMap) private var muscleMap = MuscleMap()
    @State private var savedGoalsText: String?
    @State private var savedMemoryText: String?
    @State private var savingMemory = false
    @State private var memoryError: String?
    @State private var saveError: String?
    @State private var showingBrief = false
    @State private var showingEvidence = false
    /// The entry to scroll to when Evidence opens from a tapped tag.
    @State private var evidenceTag: String?
    @State private var savedResearchText: String?
    @State private var savingResearch = false
    @State private var researchError: String?
    @State private var savedProgramText: String?
    @State private var savingProgram = false
    @State private var programError: String?
    /// The log lines as added, compared as text: a parsed session gets a new
    /// id on every render, so the sessions themselves never compare equal.
    @State private var addedLog: String?
    @State private var addingLog = false
    @State private var logError: String?
    @State private var showingProgramme = false
    /// Bumped per send, so the arrow bounces on fire.
    @State private var sent = 0
    @FocusState private var inputFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    /// The only thing that can stop Coach working now is a missing key.
    private var hasKey: Bool { CoachCredentials.hasKey }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                coachHeader
                Group {
                    if hasKey || model.isOnDevice { chat } else { needsKey }
                }
            }
            .background(Theme.backgroundView)
            .toolbar(.hidden, for: .navigationBar)
            // Both, deliberately: onChange catches a request while Coach is already
            // on screen, onAppear catches one that arrives before the tab has ever
            // been built — TabView makes its pages lazily.
            .onChange(of: store.briefRequest) { _, _ in consumeBriefRequest() }
            .onChange(of: store.programmeRequest) { _, _ in consumeProgrammeRequest() }
            .onChange(of: store.coachQuestion) { _, _ in consumeQuestion() }
            .onChange(of: model) { old, new in
                if new.isPremium, !fableAcknowledged {
                    modelBeforeFable = old.isPremium ? .sonnet : old
                    askingAboutFable = true
                }
            }
            .alert("Fable costs more", isPresented: $askingAboutFable) {
                Button("Use Fable") { fableAcknowledged = true }
                Button("Keep \(modelBeforeFable.label)", role: .cancel) { model = modelBeforeFable }
            } message: {
                Text("About twice Opus and five times Sonnet per answer, and slower. " + capNote)
            }
            .task(id: model) { if model == .qwen { QwenModel.shared.prewarm() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, model == .qwen { QwenModel.shared.prewarm() }
            }
            .onAppear {
                // Picked and then the app died under the alert: the pick was
                // stored before it was answered, so it is taken back here.
                if model.isPremium, !fableAcknowledged { model = .sonnet }
                consumeBriefRequest()
                consumeProgrammeRequest()
                consumeQuestion()
            }
            .sheet(isPresented: $showingEvidence) {
                EvidenceView(focus: evidenceTag)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showingProgramme) {
                ProgrammeView { question in ask(question) }
                    .environmentObject(store)
            }
            // A tapped [R3] in a bubble opens the evidence at that entry.
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == CoachContext.evidenceScheme else { return .systemAction }
                evidenceTag = url.lastPathComponent
                showingEvidence = true
                return .handled
            })
            .sheet(isPresented: $showingBrief) {
                BriefView(interviewDiscardsChat: !coach.isEmpty) {
                    // The sheet is already dismissing; start the interview behind it.
                    beginGoalsInterview()
                }
            }
        }
    }

    private var coachHeader: some View {
        ScreenHeader(
            "Coach",
            subtitle: coach.isResponding ? "\(model.label) · thinking…" : "\(model.label) · \(store.sessions.count) sessions in context",
            statusColor: coach.isResponding ? Theme.accent : Theme.progressing
        ) {
            HStack(spacing: 8) {
                Menu {
                    Button { showingBrief = true } label: {
                        Label("your brief", systemImage: "person.text.rectangle")
                    }
                    Button { evidenceTag = nil; showingEvidence = true } label: {
                        Label("evidence", systemImage: "books.vertical")
                    }
                    Button { showingProgramme = true } label: {
                        Label("programme", systemImage: "calendar")
                    }
                } label: {
                    Image(systemName: "person.text.rectangle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(Theme.raised, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.rule, lineWidth: 1))
                }
                .accessibilityLabel("Brief, evidence and programme")

                HeaderCircleButton(systemName: "square.and.pencil",
                                   accessibilityLabel: "New chat",
                                   tint: coach.isEmpty ? Theme.dim : .primary) {
                    coach.reset()
                    draft = ""
                    savedGoalsText = nil
                    saveError = nil
                    savedMemoryText = nil
                    memoryError = nil
                    savedResearchText = nil
                    researchError = nil
                    savedProgramText = nil
                    programError = nil
                }
                .disabled(coach.isEmpty)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: - Chat

    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if coach.isEmpty { intro } else { transcript }
                        if let error = coach.errorText { errorCard(error) }
                        Color.clear.frame(height: 1).id(bottomAnchor)
                    }
                    .padding(16)
                }
                .dismissesKeyboardOnTap()
                // Per message and at the end of an answer — not per streamed
                // chunk, which yanked the transcript back while you re-read.
                .onChange(of: coach.messages.count) { _, _ in scroll(proxy) }
                .onChange(of: coach.isResponding) { _, responding in if !responding { scroll(proxy) } }
                .onChange(of: coach.errorText) { _, _ in scroll(proxy) }
                // Coming back to a conversation lands on its latest answer, not
                // its first question. Without animation: it's where you were.
                .onAppear { if !coach.isEmpty { proxy.scrollTo(bottomAnchor, anchor: .bottom) } }
            }
            inputBar
        }
    }

    private let bottomAnchor = "coach-bottom"

    private func scroll(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.35)) {
            proxy.scrollTo(bottomAnchor, anchor: .bottom)
        }
    }

    private var transcript: some View {
        ForEach(coach.messages) { message in
            switch message.role {
            case .you:
                // A leading spacer with a floor, so a long question wraps inside a
                // bubble instead of becoming a full-width block. Your words in a
                // soft bubble; the coach's sit on the page.
                HStack {
                    Spacer(minLength: 56)
                    Text(message.text)
                        .font(.body)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(.top, 6)
            case .coach:
                coachBubble(message)
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    IconBadge(systemName: "sparkles", color: Theme.accent, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ask about your training")
                            .font(Theme.display(18, weight: .bold))
                        Text("Reads \(store.path) on every question")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.dim)
                    }
                }
                Text("Answers cite your own dates, loads, and velocity — never generic templates.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Label(coachingHint, systemImage: hasBrief ? "checkmark.seal.fill" : "doc.badge.plus")
                    .font(.caption)
                    .foregroundStyle(hasBrief ? Theme.progressing : Theme.dim)
            }
            .glassCard(glow: Theme.accent)

            Button(action: beginGoalsInterview) {
                HStack(spacing: 12) {
                    IconBadge(systemName: hasGoals ? "target" : "plus",
                              color: hasGoals ? Theme.progressing : Theme.accent,
                              size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(goalsActionTitle)
                            .font(.system(size: 15, weight: .semibold))
                        Text(goalsActionSubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.primary)
                .panel()
            }
            .buttonStyle(.cardPress)

            Eyebrow("suggested prompts")
                .padding(.horizontal, 4)
                .padding(.top, 2)

            // An empty log gets its own questions: bring history in, or start.
            ForEach(store.sessions.isEmpty ? CoachContext.firstQuestions : CoachContext.suggestedQuestions, id: \.self) { question in
                Button {
                    ask(question)
                } label: {
                    HStack(spacing: 10) {
                        Text(question)
                            .font(.system(size: 14, weight: .semibold))
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 28, height: 28)
                            .background(Theme.accent.opacity(0.12), in: Circle())
                    }
                    .foregroundStyle(.primary)
                    .panel()
                }
                .buttonStyle(.cardPress)
            }
        }
    }

    /// SwiftUI renders markdown in a string *literal*, but shows a runtime String
    /// verbatim — so the model's **bold** arrives as asterisks unless it's parsed.
    /// Inline-only preserves the line breaks that `.full` would collapse.
    /// Paragraphs and list items: a bullet sits in its own column, so a
    /// wrapped line lines up under the text, not under the dash.
    /// `cursor`: while the answer streams, a terracotta dot pulses after the
    /// last word — the answer is being written, here.
    private func proseView(_ prose: String, cursor: Bool = false) -> some View {
        let blocks = CoachContext.chatBlocks(CoachContext.chatMarkdown(prose))
        // Only a reply being written ticks; a finished one is left alone.
        return Group {
            if cursor {
                TimelineView(.periodic(from: .now, by: blink)) { tick in
                    let lit = Int(tick.date.timeIntervalSinceReferenceDate / blink) % 2 == 0
                    proseBlocks(blocks, cursor: lit)
                }
            } else {
                proseBlocks(blocks, cursor: nil)
            }
        }
    }

    /// How long the cursor stays lit, and then dark.
    private let blink: TimeInterval = 0.7

    /// `cursor`: nil for no cursor, else whether the blink is lit this tick.
    private func proseBlocks(_ blocks: [CoachContext.ChatBlock], cursor: Bool?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Thinking, before the first word: no blocks yet, only the dot.
            if blocks.isEmpty, cursor != nil {
                withCursor(Text(""), cursor)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let last = index == blocks.count - 1
                switch block {
                case .text(let text):
                    withCursor(Text(rendered(text)), last ? cursor : nil)
                case .item(let marker, let text, let level):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .foregroundStyle(marker == "•" ? Theme.accent : .secondary)
                            .monospacedDigit()
                            .frame(minWidth: 14, alignment: .trailing)
                        withCursor(Text(rendered(text)), last ? cursor : nil)
                    }
                    .padding(.leading, level == 1 ? 22 : 0)
                }
            }
        }
        .font(.body)
        .lineSpacing(4)
        .textSelection(.enabled)
    }

    /// Writing a file or reading a paper has its own label; the cursor stays out.
    private func isWritingFile(_ r: CoachContext.Reply) -> Bool {
        r.isWritingGoals || r.isWritingMemory || r.isWritingResearch
            || r.isWritingProgram || r.isWritingPrescription || r.isWritingLog
    }

    private func withCursor(_ text: Text, _ lit: Bool?) -> Text {
        guard let lit else { return text }
        return Text("\(text) \(Text("●").foregroundStyle(Theme.accent.opacity(lit ? 1 : 0.3)))")
    }

    private func rendered(_ markdown: String) -> AttributedString {
        (try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(markdown)
    }

    /// "2.6k in · 1.9k cached · 1.4k out · ~4¢".
    private func costLine(_ u: ClaudeService.Usage, _ model: CoachModelChoice) -> String {
        let dollars = model.cost(u)
        let money = dollars >= 1 ? String(format: "~$%.2f", dollars)
                  : dollars >= 0.01 ? String(format: "~%.0f¢", dollars * 100)
                  : String(format: "~%.1f¢", dollars * 100)
        let cached = u.cacheRead > 0 ? " · \(k(u.cacheRead)) cached" : ""
        let searched = (u.searches ?? 0) > 0 ? " · \(u.searches ?? 0) \(u.searches == 1 ? "search" : "searches")" : ""
        return "\(k(u.input + u.cacheRead + u.cacheWrite)) in\(cached) · \(k(u.output)) out\(searched) · \(money)"
    }

    private func k(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : String(n)
    }

    /// What the cap does, for the Fable ask: named when there is one.
    private var capNote: String {
        let cap = CoachSpend.shared.cap
        return cap > 0
            ? "The monthly cap in Settings ▸ Coach still applies: the Coach stops at $\(SpendLedger.money(cap)) a month."
            : "There is no monthly cap set in Settings ▸ Coach, so nothing stops the spend but you."
    }

    private func consumeBriefRequest() {
        guard store.briefRequest else { return }
        store.briefRequest = false
        showingBrief = true
    }

    private func consumeProgrammeRequest() {
        guard store.programmeRequest else { return }
        store.programmeRequest = false
        showingProgramme = true
    }

    /// A question from another tab: sent straight away when the coach can
    /// answer, otherwise left in the box for the lifter to send.
    private func consumeQuestion() {
        guard let question = store.coachQuestion else { return }
        // No key means no box to park it in: it waits in the store for the
        // next time this screen appears with one.
        guard hasKey || model.isOnDevice else { return }
        store.coachQuestion = nil
        if !coach.isResponding, coach.mode == .coaching {
            ask(question)
        } else {
            draft = question
        }
    }

    private func beginGoalsInterview() {
        savedGoalsText = nil
        saveError = nil
        savedMemoryText = nil
        memoryError = nil
        draft = ""
        inputFocused = false
        coach.startGoalsInterview(model: model,
                                  sessions: store.sessions,
                                  brief: store.brief,
                                  muscleMap: muscleMap,
                                  workspace: store.anthropicWorkspace)
    }

    @ViewBuilder
    private func coachBubble(_ message: CoachMessage) -> some View {
        let reply = CoachContext.parseReply(message.text, final: !message.isStreaming)

        VStack(alignment: .leading, spacing: 6) {
            if !reply.prose.isEmpty {
                proseView(reply.prose, cursor: message.isStreaming && !isWritingFile(reply) && message.isLookup != true)
            }
            if message.isStreaming, reply.isWritingGoals {
                Label("writing your goals…", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, reply.isWritingMemory {
                Label("making a note…", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, reply.isWritingResearch {
                Label("writing an evidence entry…", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, reply.isWritingProgram {
                Label("writing your programme…", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, reply.isWritingPrescription {
                Label("writing a prescription…", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, reply.isWritingLog {
                Label("writing your sessions…", systemImage: "square.and.pencil")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, message.isLookup == true {
                Label("reading the paper…", systemImage: "magnifyingglass")
                    .font(.caption).foregroundStyle(.secondary)
            } else if message.isStreaming, reply.prose.isEmpty {
                // Thinking, before the first word: the cursor on its own.
                proseView("", cursor: true)
            }
            if !message.isStreaming, let note = message.stopNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Only on the last answer: further up, the chat has moved on.
            if message.wasInterrupted, message.id == coach.messages.last?.id, !coach.isResponding {
                Button {
                    ask(message.text.isEmpty ? "You were cut off before answering. Please answer my last question."
                                             : "You were cut off. Continue from where you stopped.")
                } label: {
                    Label("continue", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.panel)
                .tint(Theme.accent)
            }
            // The API's own token counts, priced — not an estimate of them.
            if showCost, !message.isStreaming, let usage = message.usage, let model = message.model {
                Text(costLine(usage, model))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        // Straight on the page: an answer is the page, not a card in it.
        // Cards are for the things you act on below.
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)

        // The file gets its own card: it's a thing you save, not a paragraph, and a
        // raw fenced block in a chat bubble reads as noise.
        if let goals = reply.goals {
            goalsCard(goals)
        }
        // A note the coach wants to keep. Nothing is written until you say so.
        if let memory = reply.memory {
            memoryCard(memory)
        }
        // Evidence the coach has written up from a paper you gave it.
        if let research = reply.research {
            researchCard(research)
        }
        // A whole programme: a file to save, like goals.
        if let program = reply.program {
            programCard(program)
        }
        // History the coach wrote as log lines: one tap and it's in the file.
        if let log = reply.log {
            logCard(log)
        }
        // Cut off inside a file: said, not offered as half a file to save.
        if let cut = reply.cutOff {
            Label("the reply stopped partway through \(cut == "block" ? "a file" : cut), so there's nothing to save. ask again for the whole thing.",
                  systemImage: "scissors")
                .font(.footnote)
                .foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }

        // Each prescribed exercise is one tap from the Log tab — the advice
        // becoming the next set is the loop closing. Two or more and there's a
        // single button for the lot, which Log works through in order.
        if reply.prescriptions.count >= 2 {
            Button {
                store.requestLog(reply.prescriptions.map { ExerciseEntry(name: $0.name, sets: $0.sets) })
            } label: {
                Label(trainedToday ? "load for next session · \(reply.prescriptions.count) exercises"
                                   : "log the session · \(reply.prescriptions.count) exercises",
                      systemImage: "list.bullet.rectangle.portrait")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.panelProminent)
            .tint(Theme.accent)
        }
        ForEach(Array(reply.prescriptions.enumerated()), id: \.offset) { _, rx in
            prescriptionCard(rx, quiet: reply.prescriptions.count >= 2)
        }
    }

    /// Whether today's date already has exercises in the log. A prescription
    /// pressed then would land on top of today's real session, so the buttons
    /// stop saying "log" and say what they actually do: load a plan for next time.
    private var trainedToday: Bool {
        let key = Session.dateFormatter.string(from: Date())
        return store.sessions.contains { $0.dateString == key && !$0.exercises.isEmpty }
    }

    /// `quiet` when the whole-session button sits above: one filled button per
    /// screen, the per-lift ones outlined beneath it.
    private func prescriptionCard(_ rx: CoachContext.Prescription, quiet: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Theme.readableName(rx.name))
                    .font(.subheadline.weight(.bold))
                Text(rx.sets.map(\.token).joined(separator: "  "))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            let button = Button {
                store.requestLog([ExerciseEntry(name: rx.name, sets: rx.sets)])
            } label: {
                Label(trainedToday ? "load" : "log", systemImage: quiet ? "plus" : "plus.circle.fill")
                    .font(.subheadline.weight(quiet ? .semibold : .bold))
            }
            .tint(Theme.accent)
            if quiet {
                button.buttonStyle(.panel)
            } else {
                button.buttonStyle(.panelProminent)
            }
        }
        .panel()
    }

    /// A programme the coach has written. Saving replaces program.md; from then
    /// on the coach prescribes from it, and the Programme screen lists its days.
    private func programCard(_ program: String) -> some View {
        let saved = savedProgramText == program
        let parsed = Programme.parse(program)

        return VStack(alignment: .leading, spacing: 12) {
            Label(store.programPath, systemImage: "calendar")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if parsed.isEmpty {
                Text(program)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if !parsed.title.isEmpty {
                    Text(parsed.title).font(.headline)
                }
                ForEach(Array(parsed.days.enumerated()), id: \.offset) { _, day in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(day.title).font(.subheadline.weight(.bold))
                        ForEach(day.exercises) { ex in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Theme.readableName(ex.name)).font(.footnote)
                                Text(ex.scheme)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Button {
                Task {
                    savingProgram = true
                    programError = nil
                    // Against program.md as this phone last had it: one changed
                    // since — elsewhere, unseen — is asked about, not replaced.
                    // The refusal takes in the new text, so a second tap is a
                    // knowing replace.
                    switch await store.save(program, to: .program, base: store.snapshot(for: .program)) {
                    case .pushed: savedProgramText = program
                    case .conflict: programError = store.briefStatus + " Tap again to replace it with this one."
                    case .queued, .failed: programError = store.briefStatus
                    }
                    savingProgram = false
                }
            } label: {
                HStack(spacing: 8) {
                    if savingProgram { ProgressView().controlSize(.small) }
                    Text(saved ? "saved to \(store.programPath)" : "save as my programme")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.panelProminent)
            .tint(saved ? Color.secondary : Theme.accent)
            .disabled(savingProgram || saved)

            if let programError {
                Text(programError).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
        .glassCard()
    }

    /// Sessions the coach wrote from what the lifter told it. Adding merges them
    /// into training.md as one commit, each lift on its own day — the file the
    /// lifter was afraid was empty, full of their own history.
    private func logCard(_ sessions: [Session]) -> some View {
        let lines = WorkoutParser.serialize(sessions)
        let added = addedLog == lines
        let lifts = sessions.reduce(0) { $0 + $1.exercises.count }
        return VStack(alignment: .leading, spacing: 12) {
            Label("\(sessions.count) \(sessions.count == 1 ? "session" : "sessions") · \(lifts) \(lifts == 1 ? "lift" : "lifts")",
                  systemImage: "text.badge.plus")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            // The lines as they'll be in the file — check them before they're in it.
            Text(WorkoutParser.serialize(sessions))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Lifts already logged on those days: the lifter picks whether the
            // import replaces them or sits beside them — never a silent swap.
            let collisions = added ? [] : store.importCollisions(sessions)
            if !collisions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Already in your log on \(collisions.count == 1 ? "that day" : "those days"):")
                        .font(.caption.weight(.semibold))
                    ForEach(Array(collisions.prefix(6).enumerated()), id: \.offset) { _, c in
                        Text("\(c.day) · \(c.existing.name) \(c.existing.sets.map(\.token).joined(separator: " ")) — import: \(c.incoming.sets.map(\.token).joined(separator: " "))")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    if collisions.count > 6 {
                        Text("and \(collisions.count - 6) more").font(.caption2)
                    }
                }
                .foregroundStyle(Theme.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if collisions.isEmpty {
                importButton(sessions, lines: lines, replacing: false, seen: collisions,
                             title: added ? "Added to your log" : "Add to my log", prominent: true)
            } else {
                importButton(sessions, lines: lines, replacing: false, seen: collisions,
                             title: "Keep both", prominent: true)
                importButton(sessions, lines: lines, replacing: true, seen: collisions,
                             title: "Replace what's there", prominent: false)
            }

            if let logError {
                Text(logError).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
        .glassCard()
    }

    /// One way to add an import: beside what the days hold, or in place of it.
    private func importButton(_ sessions: [Session], lines: String, replacing: Bool,
                              seen: [WorkoutParser.ImportCollision],
                              title: String, prominent: Bool) -> some View {
        let added = addedLog == lines
        return Button {
            Task {
                addingLog = true
                logError = nil
                switch await store.importLog(sessions, replacing: replacing, seen: seen) {
                case .pushed, .queued: addedLog = lines
                case .failed, .conflict: logError = store.status
                }
                addingLog = false
            }
        } label: {
            HStack(spacing: 8) {
                if addingLog && prominent { ProgressView().controlSize(.small) }
                Text(title)
                    .font(.subheadline.weight(.bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.panelProminent)
        .tint(added ? Color.secondary : (prominent ? Theme.accent : Theme.warning))
        .disabled(addingLog || added)
    }

    /// Findings the coach has written up. Saving numbers them and appends them to
    /// research.md, where they become part of the brief and citable by tag.
    private func researchCard(_ entries: String) -> some View {
        let saved = savedResearchText == entries
        let lines = entries.split(separator: "\n").map(String.init)

        return VStack(alignment: .leading, spacing: 12) {
            Label(lines.count == 1 ? "evidence entry" : "\(lines.count) evidence entries", systemImage: "books.vertical")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.footnote)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                Task {
                    savingResearch = true
                    researchError = nil
                    if await store.addResearch(entries) == .pushed {
                        savedResearchText = entries
                    } else {
                        researchError = store.briefStatus
                    }
                    savingResearch = false
                }
            } label: {
                HStack(spacing: 8) {
                    if savingResearch { ProgressView().controlSize(.small) }
                    Text(saved ? "added to \(store.researchPath)" : "add to evidence")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.panelProminent)
            .tint(saved ? Color.secondary : Theme.accent)
            .disabled(savingResearch || saved)

            if let researchError {
                Text(researchError).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
        .glassCard()
    }

    /// Something the coach noticed and would like to remember. Remember appends it
    /// to coaching.md under the coach's own heading — the brief is the memory.
    private func memoryCard(_ note: String) -> some View {
        let saved = savedMemoryText == note

        return VStack(alignment: .leading, spacing: 12) {
            Label("worth remembering", systemImage: "brain")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(note)
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task {
                    savingMemory = true
                    memoryError = nil
                    if await store.remember(note) == .pushed {
                        savedMemoryText = note
                    } else {
                        memoryError = store.briefStatus
                    }
                    savingMemory = false
                }
            } label: {
                HStack(spacing: 8) {
                    if savingMemory { ProgressView().controlSize(.small) }
                    Text(saved ? "remembered in \(store.coachingPath)" : "remember")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.panelProminent)
            .tint(saved ? Color.secondary : Theme.accent)
            .disabled(savingMemory || saved)

            if let memoryError {
                Text(memoryError).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
        .glassCard()
    }

    /// A goals file the coach has written, with the one button that commits it.
    private func goalsCard(_ goals: String) -> some View {
        let saved = savedGoalsText == goals

        return VStack(alignment: .leading, spacing: 12) {
            Label(store.goalsPath, systemImage: "doc.text")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(goals)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task {
                    savingGoals = true
                    saveError = nil
                    switch await store.save(goals, to: .goals, base: store.snapshot(for: .goals)) {
                    case .pushed: savedGoalsText = goals
                    case .conflict: saveError = store.briefStatus + " Tap again to replace it with these."
                    case .queued, .failed: saveError = store.briefStatus
                    }
                    savingGoals = false
                }
            } label: {
                HStack(spacing: 8) {
                    if savingGoals { ProgressView().controlSize(.small) }
                    Text(saved ? "saved to \(store.goalsPath)" : "save to \(store.goalsPath)")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.panelProminent)
            .tint(saved ? Color.secondary : Theme.accent)   // done, not a traffic light
            .disabled(savingGoals || saved)

            // Only this save's own failure — never whatever the last load happened
            // to leave in store.status.
            if let saveError {
                Text(saveError).font(.caption2).foregroundStyle(Theme.warning)
            }
        }
        .glassCard()
    }

    private var hasBrief: Bool { store.brief.hasContent }
    private var hasGoals: Bool { !store.brief.goals.isEmpty }

    /// Typed explicitly — a ternary of two literals is ambiguous between Text's
    /// LocalizedStringKey and StringProtocol overloads.
    private var goalsActionTitle: LocalizedStringKey {
        hasGoals ? "Update your goals" : "Set up your goals"
    }

    private var goalsActionSubtitle: LocalizedStringKey {
        hasGoals
            ? "Review what's in \(store.goalsPath) and say what's changed."
            : "A few questions, then it writes your \(store.goalsPath)."
    }

    /// Typed explicitly — a ternary of two literals is ambiguous between Label's
    /// LocalizedStringKey and StringProtocol overloads.
    private var coachingHint: LocalizedStringKey {
        switch (!store.brief.coaching.isEmpty, !store.brief.goals.isEmpty) {
        case (true, true): return "Coaching to your \(store.coachingPath) and \(store.goalsPath)."
        case (true, false): return "Coaching by your \(store.coachingPath). Add a \(store.goalsPath) for what you're working toward."
        case (false, true): return "Working toward your \(store.goalsPath). Add a \(store.coachingPath) for how you like to train."
        case (false, false): return "Add a \(store.coachingPath) and \(store.goalsPath) beside your log and it coaches to your rules."
        }
    }

    private func errorCard(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(Theme.warning)
            .glassCard()
    }

    // MARK: - Input

    /// One rounded card: the question on top, the model and send underneath,
    /// with what the coach can see in a quiet line above it.
    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Before the first question there's no context to report yet, so
            // say what the picked model costs you instead.
            Text(coach.contextNote ?? model.blurb)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)

            VStack(alignment: .leading, spacing: 10) {
                TextField("ask your coach…", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .onSubmit { ask(draft) }

                HStack {
                    // A menu, not segments: four names don't fit a row, and the
                    // question box is what this bar is for.
                    Menu {
                        Picker("Model", selection: $model) {
                            ForEach(CoachModelChoice.offered) { Text($0.label).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(model.label.lowercased()).font(.footnote.weight(.medium))
                            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                        }
                        .pill()
                        .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(coach.isResponding)
                    .accessibilityLabel("Model")
                    .accessibilityValue(model.label)
                    Spacer()
                    Button {
                        if coach.isResponding { coach.cancel() } else { ask(draft) }
                    } label: {
                        Image(systemName: coach.isResponding ? "stop.fill" : "arrow.up")
                            .symbolEffect(.bounce, value: sent)
                            .font(.subheadline.weight(.bold))
                            .frame(width: 34, height: 34)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(Theme.onAccent)
                    }
                    .disabled(!coach.isResponding && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.rule, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.05), radius: 10, x: 0, y: 2)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6).padding(.bottom, 10)
        .background(Theme.ground)
    }

    private func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Busy answering: the question waits in the box, as consumeQuestion
        // does, rather than being dropped along with what was typed there.
        guard !coach.isResponding else { draft = trimmed; return }
        draft = ""
        inputFocused = false
        sent += 1
        coach.send(trimmed,
                   model: model,
                   sessions: store.sessions,
                   brief: store.brief,
                   draft: store.draft,
                   plans: store.plans,
                   muscleMap: muscleMap,
                   workspace: store.anthropicWorkspace)
    }

    // MARK: - No key

    /// Apple's model where the phone has it, else Qwen where it can run; Qwen
    /// still asks for its download when first used.
    private var onDeviceFallback: CoachModelChoice? {
        if AppleCoach.isSupported { return .onDevice }
        if QwenModel.isSupported { return .qwen }
        return nil
    }

    private var needsKey: some View {
        ContentUnavailableView {
            Label("Coach needs an API key", systemImage: "key")
        } description: {
            Text(onDeviceFallback != nil
                 ? "Coach asks Claude about your training log. Add a Claude API key to get started — it's stored in the Keychain, never in the repo. Or try a model on the phone: free and private, with a shorter memory."
                 : "Coach asks Claude about your training log. Add a Claude API key to get started — it's stored in the Keychain, never in the repo.")
        } actions: {
            Button("Open Settings") { store.selectedTab = 4 }
                .buttonStyle(.panelProminent)
                .tint(Theme.accent)
            if let fallback = onDeviceFallback {
                Button("Use the on-device model") { model = fallback }
                    .buttonStyle(.panel)
                    .tint(Theme.accent)
            }
        }
    }
}
