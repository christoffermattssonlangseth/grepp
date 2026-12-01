import SwiftUI

/// The one question a new install asks: where does the log live? Answer it
/// and you're logging. Everything else — the coach, Strava, plates — waits in
/// Settings for whenever.
struct FirstRunView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    /// Whether iCloud Drive can be used from here; checked properly, not just
    /// the cheap identity test, and re-checked on a tap of the greyed card.
    @State private var icloudReady = ICloudBackend.isAvailable
    /// The setup questions follow once the log can be written.
    @AppStorage(Prefs.intakePending) private var intakePending = false
    @State private var checkingICloud = false
    @ObservedObject private var drive = GoogleDrive.shared
    @State private var driveError: String?

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Barbell(height: 44)
            Text("Grepp")
                .font(.largeTitle.weight(.heavy))
                .fontWidth(.condensed)
            Text("Your training log is a text file you own. Where should it live?")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)

            VStack(spacing: 12) {
                choice(title: "iCloud Drive",
                       detail: icloudReady
                           ? "Synced by Apple. Shows up in the Files app as Grepp ▸ training.md."
                           : (checkingICloud ? "Checking iCloud…"
                              : "Sign in to iCloud on this phone, then tap here to check again."),
                       icon: "icloud") {
                    if icloudReady {
                        store.storage = .icloud
                        intakePending = true
                        dismiss()
                        Task { await store.load() }
                    } else {
                        Task { await checkICloud() }
                    }
                }
                .opacity(icloudReady ? 1 : 0.6)
                if GoogleDrive.isConfigured {
                    choice(title: "Google Drive",
                           detail: driveError ?? (drive.isBusy ? "Signing in…"
                               : "In a Grepp folder in your Drive. Grepp sees only the files it made."),
                           icon: "externaldrive.connected.to.line.below") {
                        Task { await useDrive() }
                    }
                    .disabled(drive.isBusy)
                }
                choice(title: "A GitHub repo I own",
                       detail: "Every set is a commit. Needs a repo and a fine-grained token, set up next.",
                       icon: "chevron.left.forwardslash.chevron.right") {
                    store.storage = .github
                    store.selectedTab = 4
                    intakePending = true
                    dismiss()
                }
            }
            .padding(.horizontal, 20)

            Text("You can change this later in Settings. The file format is the same either way.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.backgroundView)
        .interactiveDismissDisabled()
        .task { await checkICloud() }
    }

    private func useDrive() async {
        driveError = nil
        do {
            if !drive.isSignedIn { try await drive.signIn() }
            store.storage = .drive
            intakePending = true
            dismiss()
            await store.load()
        } catch GoogleDrive.DriveError.cancelled {
        } catch {
            driveError = error.localizedDescription
        }
    }

    private func checkICloud() async {
        checkingICloud = true
        icloudReady = await ICloudBackend.available()
        checkingICloud = false
    }

    private func choice(title: String, detail: String, icon: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassCard()
    }
}
