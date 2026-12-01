import XCTest
@testable import LiftLogCore

/// Strava's sign-in callback is checked, and a refresh out on the network
/// can't undo a disconnect or a newer connection. The token exchange is a
/// local mock throughout.
final class StravaAuthTests: XCTestCase {

    // MARK: - OAuth state and callback

    private func callback(_ query: String, base: String = "grepp://localhost/strava") -> URL {
        URL(string: base + "?" + query)!
    }

    func testEveryAttemptHasItsOwnState() {
        let states = (0..<50).map { _ in StravaOAuth.newState() }
        XCTAssertEqual(Set(states).count, 50)
        XCTAssertTrue(states.allSatisfy { $0.count >= 40 && !$0.contains("+") && !$0.contains("/") && !$0.contains("=") })
    }

    func testTheConsentURLCarriesTheState() throws {
        let url = StravaOAuth.authorizeURL(clientID: "123", scope: "activity:write", state: "s1")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "state" }?.value, "s1")
        XCTAssertEqual(items.first { $0.name == "redirect_uri" }?.value, StravaOAuth.redirect)
    }

    func testAMatchingCallbackGivesTheCode() throws {
        XCTAssertEqual(try StravaOAuth.code(from: callback("state=s1&code=abc&scope=read,activity:write"),
                                            expectedState: "s1", requiredScope: "activity:write"), "abc")
    }

    func testAnotherAttemptsStateIsRefused() {
        XCTAssertThrowsError(try StravaOAuth.code(from: callback("state=other&code=abc&scope=activity:write"),
                                                  expectedState: "s1", requiredScope: "activity:write")) {
            XCTAssertEqual($0 as? StravaOAuth.CallbackError, .stateMismatch)
        }
        XCTAssertThrowsError(try StravaOAuth.code(from: callback("code=abc&scope=activity:write"),
                                                  expectedState: "s1", requiredScope: "activity:write")) {
            XCTAssertEqual($0 as? StravaOAuth.CallbackError, .stateMismatch, "no state at all")
        }
    }

    func testAnotherDestinationIsRefused() {
        for base in ["grepp://evil/strava", "grepp://localhost/other", "other://localhost/strava", "grepp://localhost/strava/x"] {
            XCTAssertThrowsError(try StravaOAuth.code(from: callback("state=s1&code=abc&scope=activity:write", base: base),
                                                      expectedState: "s1", requiredScope: "activity:write"), base) {
                XCTAssertEqual($0 as? StravaOAuth.CallbackError, .wrongDestination)
            }
        }
    }

    func testDeniedAndUnscopedAreTold() {
        XCTAssertThrowsError(try StravaOAuth.code(from: callback("state=s1&error=access_denied"),
                                                  expectedState: "s1", requiredScope: "activity:write")) {
            XCTAssertEqual($0 as? StravaOAuth.CallbackError, .denied)
        }
        XCTAssertThrowsError(try StravaOAuth.code(from: callback("state=s1&code=abc&scope=read"),
                                                  expectedState: "s1", requiredScope: "activity:write")) {
            XCTAssertEqual($0 as? StravaOAuth.CallbackError, .noWriteScope)
        }
    }

    // MARK: - Refresh races

    private struct T: Equatable, Sendable { var access: String; var refresh: String }

    /// An exchange that waits until the test lets it answer.
    private actor Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private(set) var calls = 0
        func wait() async {
            calls += 1
            await withCheckedContinuation { waiting = $0 }
        }
        func open() { waiting?.resume(); waiting = nil }
        var isWaiting: Bool { waiting != nil }
    }

    @MainActor
    private func untilWaiting(_ gate: Gate) async {
        for _ in 0..<1000 where !(await gate.isWaiting) { await Task.yield() }
    }

    @MainActor
    func testARefreshDoesNotRestoreTokensAfterDisconnect() async {
        var saved: [T?] = []
        let keeper = TokenKeeper<T>(T(access: "a1", refresh: "r1")) { saved.append($0) }
        let gate = Gate()
        let refresh = Task { @MainActor in
            try await keeper.refresh { old in await gate.wait(); return T(access: "a2", refresh: old.refresh + "'") }
        }
        await untilWaiting(gate)
        keeper.replace(nil)                       // disconnect while it's out
        await gate.open()
        do { _ = try await refresh.value; XCTFail("should be superseded") } catch {
            XCTAssertEqual(error as? TokenKeeper<T>.KeeperError, .superseded)
        }
        XCTAssertNil(keeper.tokens)
        XCTAssertEqual(saved, [nil], "the Keychain never got the refreshed tokens back")
    }

    @MainActor
    func testARefreshDoesNotOverwriteANewerConnection() async {
        let keeper = TokenKeeper<T>(T(access: "a1", refresh: "r1")) { _ in }
        let gate = Gate()
        let refresh = Task { @MainActor in
            try await keeper.refresh { _ in await gate.wait(); return T(access: "old-refreshed", refresh: "r1'") }
        }
        await untilWaiting(gate)
        keeper.replace(T(access: "new", refresh: "n1"))   // reconnected meanwhile
        await gate.open()
        _ = try? await refresh.value
        XCTAssertEqual(keeper.tokens, T(access: "new", refresh: "n1"))
    }

    @MainActor
    func testOverlappingRefreshesShareOneExchange() async throws {
        let keeper = TokenKeeper<T>(T(access: "a1", refresh: "r1")) { _ in }
        let gate = Gate()
        let exchange: @Sendable (T) async throws -> T = { _ in await gate.wait(); return T(access: "a2", refresh: "r2") }
        let first = Task { @MainActor in try await keeper.refresh(exchange) }
        await untilWaiting(gate)
        let second = Task { @MainActor in try await keeper.refresh(exchange) }
        await Task.yield()
        await gate.open()
        let a = try await first.value, b = try await second.value
        XCTAssertEqual(a, b)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1, "a rotating refresh token is spent once")
        XCTAssertEqual(keeper.tokens, T(access: "a2", refresh: "r2"))
    }

    @MainActor
    func testARevocationOnlyClearsTheTokensItWasFor() {
        let keeper = TokenKeeper<T>(T(access: "a1", refresh: "r1")) { _ in }
        let generation = keeper.generation
        keeper.replace(T(access: "new", refresh: "n1"))
        XCTAssertFalse(keeper.replace(nil, ifStill: generation))
        XCTAssertNotNil(keeper.tokens)
        XCTAssertTrue(keeper.replace(nil, ifStill: keeper.generation))
        XCTAssertNil(keeper.tokens)
    }

    @MainActor
    func testRefreshWithNothingHeldSaysNotConnected() async {
        let keeper = TokenKeeper<T>(nil) { _ in }
        do { _ = try await keeper.refresh { $0 }; XCTFail() } catch {
            XCTAssertEqual(error as? TokenKeeper<T>.KeeperError, .notConnected)
        }
    }
}
