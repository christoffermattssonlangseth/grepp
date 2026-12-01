import Foundation

/// One file, wherever it lives: the backend, and for GitHub the repository and
/// branch, then the path. Everything the app keeps on the phone about a file —
/// its cached content, the writes queued for it, the velocity lines waiting
/// for it — is keyed by this, so a change of repo, branch, path or backend
/// never shows one file's history under another's name or replays one file's
/// writes into another.
///
/// An operation takes its destination once, at the start, and keeps it across
/// every await: a path being typed in Settings while a save is in flight must
/// not send the second half of the save somewhere else.
struct FileDestination: Hashable, Codable {
    enum Backend: String, Codable { case icloud, github, drive }

    let backend: Backend
    /// GitHub: the repo's owner, trimmed, case kept for the API. Google Drive:
    /// the signed-in account's Drive id, so one account's queue is never sent
    /// to another's Drive. Empty for iCloud.
    let owner: String
    let repo: String
    /// GitHub only; empty for iCloud and Google Drive.
    let branch: String
    /// Normalised: see `normalize(path:)`.
    let path: String

    init(backend: Backend, owner: String = "", repo: String = "", branch: String = "", path: String) {
        self.backend = backend
        let trim = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if backend == .github {
            self.owner = trim(owner)
            self.repo = trim(repo)
            let b = trim(branch)
            self.branch = b.isEmpty ? "main" : b
        } else if backend == .drive {
            self.owner = trim(owner)
            self.repo = ""
            self.branch = ""
        } else {
            self.owner = ""
            self.repo = ""
            self.branch = ""
        }
        self.path = Self.normalize(path: path)
    }

    static func github(owner: String, repo: String, branch: String, path: String) -> FileDestination {
        FileDestination(backend: .github, owner: owner, repo: repo, branch: branch, path: path)
    }

    static func icloud(path: String) -> FileDestination {
        FileDestination(backend: .icloud, path: path)
    }

    /// A file in the `Grepp` folder of a Google Drive; `account` is the
    /// account's Drive id (`permissionId`).
    static func drive(account: String, path: String) -> FileDestination {
        FileDestination(backend: .drive, owner: account, path: path)
    }

    /// `./notes//goals.md ` → `notes/goals.md`, and `notes/../training.md`
    /// → `training.md`: the path as the file system resolves it. Whitespace,
    /// `.` parts and slashes at either end dropped, runs of slashes collapsed,
    /// `..` taken back a folder. A path that climbs out of the folder keeps a
    /// leading `..` and is not `isValid`.
    static func normalize(path: String) -> String {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [Substring] = []
        for part in p.split(separator: "/", omittingEmptySubsequences: true) where part != "." {
            if part == "..", let last = out.last, last != ".." { out.removeLast() } else { out.append(part) }
        }
        return out.joined(separator: "/")
    }

    /// A file inside the app's folder or the repo: set, and not climbing out.
    var isValid: Bool { !path.isEmpty && !path.split(separator: "/").contains("..") }

    /// The path as compared for sameness: precomposed Unicode (APFS treats
    /// `é` and `e` + accent as one name) and folded case.
    var comparablePath: String {
        path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    /// Same file: same place and the same resolved path ignoring case and
    /// Unicode composition — iCloud Drive's file system ignores both, and on
    /// GitHub two paths a letter's case apart are a trap worth refusing anyway.
    func sameFile(as other: FileDestination) -> Bool {
        backend == other.backend
            && owner.lowercased() == other.owner.lowercased()
            && repo.lowercased() == other.repo.lowercased()
            && branch == other.branch
            && comparablePath == other.comparablePath
    }

    /// A stable key for what the phone keeps about this file. Owner and repo
    /// are matched without case, as GitHub does.
    func key(_ kind: Kind) -> String {
        let parts = [backend.rawValue, owner.lowercased(), repo.lowercased(), branch, path].map(Self.escape)
        return "dest2|" + parts.joined(separator: "|") + "|" + kind.rawValue
    }

    /// What is kept: the log's content, its queued writes, a brief file's
    /// content, the velocity lines waiting for a file.
    enum Kind: String, CaseIterable { case log, pending, brief, outbox }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "|", with: "%7C")
    }

    private static func unescape(_ s: Substring) -> String {
        s.replacingOccurrences(of: "%7C", with: "|").replacingOccurrences(of: "%25", with: "%")
    }

    /// The destination and kind a `key(_:)` names; nil for any other key.
    static func parse(key: String) -> (destination: FileDestination, kind: Kind)? {
        let parts = key.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 7, parts[0] == "dest2",
              let backend = Backend(rawValue: unescape(parts[1])),
              let kind = Kind(rawValue: String(parts[6])) else { return nil }
        let dest = FileDestination(backend: backend, owner: unescape(parts[2]), repo: unescape(parts[3]),
                                   branch: unescape(parts[4]), path: unescape(parts[5]))
        return (dest, kind)
    }

    /// Where it is, for a person: `owner/repo · main:training.md`, `iCloud Drive · training.md`,
    /// `Google Drive · training.md`.
    var place: String {
        switch backend {
        case .github: return "\(owner)/\(repo) · \(branch):\(path)"
        case .icloud: return "iCloud Drive · \(path)"
        case .drive: return "Google Drive · \(path)"
        }
    }
}

/// Paths that name the same file. A brief file on the log's path would be
/// saved over the log whole; two brief files on one path would save over each
/// other. Each such path is named, with what else is on it.
enum FilePaths {
    /// For each named destination, the name of the first *other* one that is
    /// the same file. Empty paths are unset and never collide.
    static func collisions(_ named: [(name: String, destination: FileDestination)]) -> [String: String] {
        var out: [String: String] = [:]
        for (i, a) in named.enumerated() where !a.destination.path.isEmpty {
            if let b = named.enumerated().first(where: { j, b in
                j != i && !b.destination.path.isEmpty && b.destination.sameFile(as: a.destination)
            }) {
                out[a.name] = b.element.name
            }
        }
        return out
    }
}

/// The keys the phone used before files were keyed by `FileDestination`.
///
/// Only some of them say which file they were for. An iCloud log key names
/// its path, and iCloud has one folder, so its cache and queue move straight
/// to their new keys. Everything else lacks part of its identity — GitHub
/// keys never named the repository, and the brief caches and velocity outbox
/// never named a path — so it is *not* assigned to whatever is configured at
/// upgrade, which may not be what it was written for. It stays under its old
/// key, untouched, until the lifter assigns it to a repo (`newKey(for:owner:…)`)
/// or discards it. Caches among it are only caches; queued writes and
/// velocity lines are what's worth recovering.
enum LegacyStorageKeys {
    /// What a legacy key held.
    enum Content: Equatable {
        /// The log's cache, or its queued writes, at a branch and path.
        case log(branch: String, path: String, queue: Bool)
        /// A brief file's cache, by its old name: `coaching`, `goals`…
        case brief(name: String)
        /// velocity.md lines waiting to be written.
        case velocityOutbox
    }

    struct Legacy: Equatable {
        var key: String
        var backend: FileDestination.Backend
        var content: Content
    }

    static let briefNames = ["coaching", "goals", "research", "program", "velocity"]

    /// Read an old key, or nil for anything that isn't one.
    static func parse(_ key: String) -> Legacy? {
        let backend: FileDestination.Backend
        let rest: Substring
        if key.hasPrefix("gh_") { backend = .github; rest = key.dropFirst(2) }
        else if key.hasPrefix("icloud_") { backend = .icloud; rest = key.dropFirst(6) }
        else { return nil }

        // `_velocity_outbox`: lines waiting for velocity.md.
        if rest == "_velocity_outbox" { return Legacy(key: key, backend: backend, content: .velocityOutbox) }
        // `_cache`, `_pending`: the log at training.md on main.
        if rest == "_cache" { return Legacy(key: key, backend: backend, content: .log(branch: "main", path: "training.md", queue: false)) }
        if rest == "_pending" { return Legacy(key: key, backend: backend, content: .log(branch: "main", path: "training.md", queue: true)) }
        // `_<branch>:<path>_cache` / `_pending`: the log anywhere else. A git
        // branch can't hold a colon, so the first one ends it.
        if let colon = rest.firstIndex(of: ":") {
            let branch = String(rest[rest.index(after: rest.startIndex)..<colon])
            let tail = rest[rest.index(after: colon)...]
            if tail.hasSuffix("_cache") {
                return Legacy(key: key, backend: backend, content: .log(branch: branch, path: String(tail.dropLast(6)), queue: false))
            }
            if tail.hasSuffix("_pending") {
                return Legacy(key: key, backend: backend, content: .log(branch: branch, path: String(tail.dropLast(8)), queue: true))
            }
            return nil
        }
        // `_<file>_cache`: a brief file.
        if rest.hasSuffix("_cache") {
            let name = String(rest.dropFirst().dropLast(6))
            if briefNames.contains(name) { return Legacy(key: key, backend: backend, content: .brief(name: name)) }
        }
        return nil
    }

    /// Whether the key says all of where it belongs: only the iCloud log's.
    static func isComplete(_ legacy: Legacy) -> Bool {
        if legacy.backend == .icloud, case .log = legacy.content { return true }
        return false
    }

    /// `(old key, new key)` for the old keys that can move without a guess:
    /// the iCloud log's cache and queue.
    static func automaticMigrations(existing keys: [String]) -> [(from: String, to: String)] {
        keys.compactMap(parse).filter(isComplete).compactMap { legacy in
            newKey(for: legacy, owner: "", repo: "", branch: "", briefPaths: [:], velocityPath: "").map { (legacy.key, $0) }
        }.sorted { $0.from < $1.from }
    }

    /// The old keys left waiting for the lifter: everything not complete.
    static func unassigned(existing keys: [String]) -> [Legacy] {
        keys.compactMap(parse).filter { !isComplete($0) }.sorted { $0.key < $1.key }
    }

    /// Where an old key's contents go once the lifter names the repo (GitHub)
    /// and the paths the brief and velocity files have now. Nil when there
    /// is nowhere sensible: no repo given for a GitHub key, or a blank path.
    static func newKey(for legacy: Legacy, owner: String, repo: String, branch: String,
                       briefPaths: [String: String], velocityPath: String) -> String? {
        func dest(branch: String, path: String) -> FileDestination? {
            let d: FileDestination = legacy.backend == .github
                ? .github(owner: owner, repo: repo, branch: branch, path: path)
                : .icloud(path: path)
            if legacy.backend == .github, d.owner.isEmpty || d.repo.isEmpty { return nil }
            return d.isValid ? d : nil
        }
        switch legacy.content {
        case .log(let b, let path, let queue):
            return dest(branch: b, path: path)?.key(queue ? .pending : .log)
        case .brief(let name):
            return briefPaths[name].flatMap { dest(branch: branch, path: $0) }?.key(.brief)
        case .velocityOutbox:
            return dest(branch: branch, path: velocityPath)?.key(.outbox)
        }
    }
}
