import SwiftUI

/// A searchable sheet for choosing an exercise: your own history first,
/// then the built-in library. Typing a new name that matches nothing
/// offers a "Use …" row so you can add anything.
struct ExercisePickerView: View {
    let history: [String]
    /// Off for choosing among lifts already logged: no library, no new names.
    var library = true
    /// A colour per lift that has a state to show — progressing, stalled —
    /// drawn as a dot before its name; lifts not in it get no dot.
    var marks: [String: Color] = [:]
    /// What the dot means, for VoiceOver, keyed like `marks`.
    var markNames: [String: String] = [:]
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: Store
    @AppStorage(Prefs.liftShelf) private var shelf = LiftShelf()
    @State private var query = ""
    @State private var showOlder = false

    private var lastDone: [String: Date] { LiftShelf.lastDone(in: store.sessions) }

    /// What the file will call it: lowercase, spaces and underscores as "-",
    /// so "leg press" finds and becomes `leg-press`.
    private var normalizedQuery: String {
        MuscleMap.key(query)
    }

    private var filteredHistory: [String] {
        filter(history)
    }

    private var filteredLibrary: [String] {
        guard library else { return [] }
        let inHistory = Set(history.map { $0.lowercased() })
        return filter(ExerciseLibrary.all.filter { !inHistory.contains($0.lowercased()) })
    }

    private var exactMatchExists: Bool {
        !normalizedQuery.isEmpty &&
        (history + ExerciseLibrary.all).contains { $0.lowercased() == normalizedQuery }
    }

    private func filter(_ names: [String]) -> [String] {
        guard !normalizedQuery.isEmpty else { return names }
        return names.filter { $0.lowercased().contains(normalizedQuery) }
    }

    var body: some View {
        NavigationStack {
            List {
                if library && !normalizedQuery.isEmpty && !exactMatchExists {
                    Section {
                        Button {
                            pick(normalizedQuery)
                        } label: {
                            Label("Use “\(normalizedQuery)”", systemImage: "plus.circle.fill")
                        }
                    }
                }

                if !normalizedQuery.isEmpty {
                    // A search looks through everything, hidden lifts too:
                    // it's how one comes back.
                    if !filteredHistory.isEmpty {
                        let last = lastDone
                        Section(library ? "Your lifts" : "In your log") {
                            ForEach(filteredHistory, id: \.self) { historyRow($0, last: last) }
                        }
                    }
                } else {
                    let last = lastDone
                    let split = shelf.sort(history, lastDone: last)
                    if !split.recent.isEmpty {
                        Section {
                            ForEach(split.recent, id: \.self) { historyRow($0, last: last) }
                        } header: {
                            Text(library ? "Your lifts" : "In your log")
                        } footer: {
                            if split.older.isEmpty { hiddenFooter(last) }
                        }
                    }
                    if !split.older.isEmpty {
                        Section {
                            DisclosureGroup(isExpanded: $showOlder) {
                                ForEach(split.older, id: \.self) { historyRow($0, last: last) }
                            } label: {
                                Text("Not done in 8 weeks · \(split.older.count)")
                                    .foregroundStyle(.secondary)
                            }
                        } footer: {
                            hiddenFooter(last)
                        }
                    }
                }

                if !filteredLibrary.isEmpty {
                    Section("Library") {
                        ForEach(filteredLibrary, id: \.self) { row($0) }
                    }
                }
            }
            .searchable(text: $query, prompt: library ? "Search or type a new lift" : "Search your lifts")
            .navigationTitle("choose a lift")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func row(_ name: String) -> some View { row(name, picks: name) }

    /// A logged lift: swipe to hide it from the list, or, found by search
    /// while hidden, to bring it back.
    private func historyRow(_ name: String, last: [String: Date]) -> some View {
        let hidden = shelf.isHidden(name, lastDone: last[name.lowercased()])
        return row(library ? name : Theme.readableName(name), picks: name)
            .opacity(hidden ? 0.5 : 1)
            .swipeActions(edge: .trailing) {
                if hidden {
                    Button("Show") { shelf.hidden[name.lowercased()] = nil }
                        .tint(Theme.accent)
                } else if LiftShelf.canHide(lastDone: last[name.lowercased()]) {
                    Button("Hide", systemImage: "eye.slash") { shelf.hide(name) }
                        .tint(.gray)
                }
            }
    }

    private func hiddenCount(_ last: [String: Date]) -> Int {
        history.filter { shelf.isHidden($0, lastDone: last[$0.lowercased()]) }.count
    }

    @ViewBuilder
    private func hiddenFooter(_ last: [String: Date]) -> some View {
        let n = hiddenCount(last)
        if n > 0 {
            Text("\(n) hidden. Search to find \(n == 1 ? "it" : "them"); logging a lift again brings it back.")
        } else {
            Text("Swipe a lift to hide it. Your log keeps it either way.")
        }
    }

    private func row(_ label: String, picks name: String) -> some View {
        Button { pick(name) } label: {
            HStack(spacing: 10) {
                if let mark = marks[name] {
                    Circle().fill(mark).frame(width: 8, height: 8)
                }
                Text(label)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(markNames[name].map { "\(label), \($0)" } ?? label)
    }

    private func pick(_ name: String) {
        onPick(name)
        dismiss()
    }
}
