import XCTest
@testable import LiftLogCore

/// What the phone keeps about a file is keyed by where the file is — repo
/// and branch included — and keys from before that are carried over once.
final class FileDestinationTests: XCTestCase {

    // MARK: - Keys

    func testAnotherRepoIsAnotherKey() {
        let a = FileDestination.github(owner: "me", repo: "training", branch: "main", path: "training.md")
        let b = FileDestination.github(owner: "me", repo: "other", branch: "main", path: "training.md")
        let c = FileDestination.github(owner: "someone", repo: "training", branch: "main", path: "training.md")
        for kind in FileDestination.Kind.allCases {
            XCTAssertNotEqual(a.key(kind), b.key(kind), "a queue for one repo must never replay into another")
            XCTAssertNotEqual(a.key(kind), c.key(kind))
        }
    }

    func testBranchPathAndBackendAreInTheKey() {
        let base = FileDestination.github(owner: "me", repo: "r", branch: "main", path: "training.md")
        XCTAssertNotEqual(base.key(.log), FileDestination.github(owner: "me", repo: "r", branch: "dev", path: "training.md").key(.log))
        XCTAssertNotEqual(base.key(.log), FileDestination.github(owner: "me", repo: "r", branch: "main", path: "log.md").key(.log))
        XCTAssertNotEqual(base.key(.log), FileDestination.icloud(path: "training.md").key(.log))
    }

    func testKindsOfOneFileDoNotShareAKey() {
        let d = FileDestination.icloud(path: "training.md")
        XCTAssertEqual(Set(FileDestination.Kind.allCases.map(d.key)).count, FileDestination.Kind.allCases.count)
    }

    func testOwnerAndRepoMatchWithoutCaseAsGitHubDoes() {
        let a = FileDestination.github(owner: "Me", repo: "Training", branch: "main", path: "training.md")
        let b = FileDestination.github(owner: " me ", repo: "training", branch: "main", path: "training.md")
        XCTAssertEqual(a.key(.pending), b.key(.pending))
    }

    func testSeparatorInAPartCannotForgeAnotherKey() {
        let a = FileDestination.github(owner: "a|b", repo: "c", branch: "main", path: "x.md")
        let b = FileDestination.github(owner: "a", repo: "b|c", branch: "main", path: "x.md")
        XCTAssertNotEqual(a.key(.log), b.key(.log))
    }

    func testPathsAreNormalised() {
        XCTAssertEqual(FileDestination.normalize(path: " ./notes//goals.md/ "), "notes/goals.md")
        XCTAssertEqual(FileDestination.normalize(path: "/training.md"), "training.md")
        XCTAssertEqual(FileDestination.icloud(path: "/training.md").key(.log), FileDestination.icloud(path: "training.md").key(.log))
    }

    func testICloudIgnoresRepoAndBranch() {
        XCTAssertEqual(FileDestination(backend: .icloud, owner: "x", repo: "y", branch: "z", path: "t.md"),
                       FileDestination.icloud(path: "t.md"))
    }

    func testEmptyBranchIsMain() {
        XCTAssertEqual(FileDestination.github(owner: "o", repo: "r", branch: " ", path: "t.md").branch, "main")
    }

    // MARK: - Collisions

    private func named(_ pairs: [(String, String)], backend: FileDestination.Backend = .icloud) -> [(name: String, destination: FileDestination)] {
        pairs.map { ($0.0, FileDestination(backend: backend, owner: "o", repo: "r", branch: "main", path: $0.1)) }
    }

    func testBriefOnTheLogsPathCollides() {
        let c = FilePaths.collisions(named([("log", "training.md"), ("goals", "./Training.md"), ("coaching", "coaching.md")]))
        XCTAssertEqual(c["goals"], "log", "saving goals would replace the log whole")
        XCTAssertEqual(c["log"], "goals")
        XCTAssertNil(c["coaching"])
    }

    func testTwoBriefFilesOnOnePathCollide() {
        let c = FilePaths.collisions(named([("log", "training.md"), ("coaching", "notes.md"), ("goals", "notes.md")], backend: .github))
        XCTAssertEqual(c["coaching"], "goals")
        XCTAssertEqual(c["goals"], "coaching")
    }

    func testEmptyPathsNeverCollide() {
        let c = FilePaths.collisions(named([("log", "training.md"), ("goals", ""), ("research", " ")]))
        XCTAssertTrue(c.isEmpty)
    }

    func testDotDotIsResolvedSoItCantDodgeACollision() {
        XCTAssertEqual(FileDestination.normalize(path: "notes/../training.md"), "training.md")
        let c = FilePaths.collisions(named([("log", "training.md"), ("goals", "notes/../training.md")]))
        XCTAssertEqual(c["goals"], "log")
    }

    func testAPathClimbingOutIsInvalid() {
        XCTAssertFalse(FileDestination.icloud(path: "../training.md").isValid)
        XCTAssertFalse(FileDestination.icloud(path: "a/../../x.md").isValid)
        XCTAssertFalse(FileDestination.icloud(path: "  ").isValid)
        XCTAssertTrue(FileDestination.icloud(path: "a/../x.md").isValid)
    }

    func testUnicodeCompositionDoesNotDodgeACollision() {
        let composed = "tr\u{00E9}ning.md"      // é, one scalar
        let decomposed = "tre\u{0301}ning.md"   // e + combining acute
        let c = FilePaths.collisions(named([("log", composed), ("goals", decomposed)]))
        XCTAssertEqual(c["goals"], "log", "APFS treats both spellings as one name")
    }

    // MARK: - Legacy keys

    private func gh(_ branch: String, _ path: String, owner: String = "me", repo: String = "training") -> FileDestination {
        .github(owner: owner, repo: repo, branch: branch, path: path)
    }

    private let briefPaths = ["coaching": "coaching.md", "goals": "goals.md", "research": "research.md",
                              "program": "program.md", "velocity": "velocity.md"]

    private func assigned(_ key: String, owner: String = "me", repo: String = "training", branch: String = "dev") -> String? {
        LegacyStorageKeys.parse(key).flatMap {
            LegacyStorageKeys.newKey(for: $0, owner: owner, repo: repo, branch: branch,
                                     briefPaths: briefPaths, velocityPath: "velocity.md")
        }
    }

    func testOnlyTheICloudLogMovesOnItsOwn() {
        let keys = ["gh_cache", "gh_pending", "gh_dev:x.md_pending", "gh_goals_cache", "gh_velocity_outbox",
                    "icloud_cache", "icloud_pending", "icloud_main:log.md_cache", "icloud_goals_cache",
                    "icloud_velocity_outbox", "storage"]
        let moves = LegacyStorageKeys.automaticMigrations(existing: keys)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: moves.map { ($0.from, $0.to) }), [
            "icloud_cache": FileDestination.icloud(path: "training.md").key(.log),
            "icloud_pending": FileDestination.icloud(path: "training.md").key(.pending),
            "icloud_main:log.md_cache": FileDestination.icloud(path: "log.md").key(.log),
        ], "a GitHub key never named its repo, and brief caches and the outbox never named a path")
    }

    func testEverythingWithoutItsFullIdentityWaitsToBeAssigned() {
        let keys = ["gh_cache", "gh_pending", "gh_dev:x.md_pending", "gh_goals_cache", "gh_velocity_outbox",
                    "icloud_cache", "icloud_goals_cache", "icloud_velocity_outbox", "gh_owner", "session_draft"]
        XCTAssertEqual(LegacyStorageKeys.unassigned(existing: keys).map(\.key), [
            "gh_cache", "gh_dev:x.md_pending", "gh_goals_cache", "gh_pending", "gh_velocity_outbox",
            "icloud_goals_cache", "icloud_velocity_outbox",
        ])
    }

    func testAssignedLegacyLogKeysGoToTheNamedRepoKeepingBranchAndPath() {
        XCTAssertEqual(assigned("gh_cache"), gh("main", "training.md").key(.log))
        XCTAssertEqual(assigned("gh_pending"), gh("main", "training.md").key(.pending))
        XCTAssertEqual(assigned("gh_dev:logs/2026.md_pending"), gh("dev", "logs/2026.md").key(.pending))
        XCTAssertEqual(assigned("gh_release/1:my_cache.md_cache"), gh("release/1", "my_cache.md").key(.log),
                       "only the last suffix ends the path")
        XCTAssertEqual(assigned("gh_pending", owner: "other", repo: "repo"),
                       gh("main", "training.md", owner: "other", repo: "repo").key(.pending),
                       "the repo is the one the lifter names, not one guessed at upgrade")
    }

    func testAssignedBriefAndOutboxKeysGoToTheirCurrentPaths() {
        XCTAssertEqual(assigned("gh_goals_cache"), gh("dev", "goals.md").key(.brief))
        XCTAssertEqual(assigned("icloud_program_cache"), FileDestination.icloud(path: "program.md").key(.brief))
        XCTAssertEqual(assigned("gh_velocity_outbox"), gh("dev", "velocity.md").key(.outbox))
        XCTAssertEqual(assigned("icloud_velocity_outbox"), FileDestination.icloud(path: "velocity.md").key(.outbox))
    }

    func testAGitHubKeyNeedsARepoToGoTo() {
        XCTAssertNil(assigned("gh_pending", owner: "", repo: ""))
        XCTAssertNil(assigned("gh_pending", owner: "me", repo: " "))
        XCTAssertNotNil(assigned("icloud_velocity_outbox", owner: "", repo: ""), "iCloud needs no repo")
    }

    func testOtherKeysAreNotLegacy() {
        for key in ["gh_owner", "gh_repo", "gh_path", "gh_branch", "gh_coaching_path", "gh_velocity_path",
                    "storage", "session_draft", "velocity_request", "strava_posts", "ghost_cache_x", "gh_unknown_cache",
                    FileDestination.icloud(path: "training.md").key(.log)] {
            XCTAssertNil(LegacyStorageKeys.parse(key), key)
        }
    }
}
