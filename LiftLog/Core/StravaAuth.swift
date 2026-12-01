import Foundation

/// Strava's OAuth sign-in, the parts that need no network: the consent URL
/// with a fresh `state` for each attempt, and the checks on what comes back.
enum StravaOAuth {
    static let redirect = "grepp://localhost/strava"

    enum CallbackError: Error, Equatable {
        /// Not the redirect this app asked for.
        case wrongDestination
        /// No `state`, or another attempt's: not the answer to this sign-in.
        case stateMismatch
        /// The athlete said no, or the page came back without a code.
        case denied
        /// Signed in, but without permission to post.
        case noWriteScope
    }

    /// 32 random bytes, URL-safe base64: unguessable, and new every attempt.
    static func newState() -> String {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func authorizeURL(clientID: String, scope: String, state: String) -> URL {
        var parts = URLComponents(string: "https://www.strava.com/oauth/authorize")!
        parts.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "approval_prompt", value: "auto"),
            .init(name: "scope", value: scope),
            .init(name: "state", value: state),
        ]
        return parts.url!
    }

    /// The authorization code from Strava's redirect, once the redirect is
    /// this app's own, answers this attempt's `state`, and carries `scope`.
    static func code(from callback: URL, expectedState: String, requiredScope: String) throws -> String {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let expected = URLComponents(string: redirect),
              parts.scheme?.lowercased() == expected.scheme,
              parts.host?.lowercased() == expected.host,
              parts.path == expected.path
        else { throw CallbackError.wrongDestination }
        let items = parts.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let state = value("state"), !expectedState.isEmpty, constantTimeEqual(state, expectedState) else {
            throw CallbackError.stateMismatch
        }
        if value("error") != nil { throw CallbackError.denied }
        guard let code = value("code"), !code.isEmpty else { throw CallbackError.denied }
        let granted = value("scope")?.split(separator: ",").map(String.init) ?? []
        guard granted.contains(requiredScope) else { throw CallbackError.noWriteScope }
        return code
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// The tokens held for a connection, and the rule that keeps a refresh from
/// undoing what happened while it was out.
///
/// A refresh is a network round trip. Disconnecting, or connecting again,
/// during one must win: the refresh's answer is for tokens no longer held,
/// so it's dropped (`superseded`) rather than written back — which would
/// restore a connection the athlete just ended, or replace the new one.
/// Refreshes that overlap share one exchange, so a refresh token Strava
/// rotates is spent once.
@MainActor
final class TokenKeeper<Tokens: Equatable & Sendable> {
    enum KeeperError: Error, Equatable {
        case notConnected
        /// The tokens changed while this was out; ask again.
        case superseded
    }

    private(set) var tokens: Tokens?
    /// Bumped by every connect, disconnect or revocation.
    private(set) var generation = 0
    private var refreshing: (generation: Int, task: Task<Tokens, Error>)?
    private let persist: (Tokens?) -> Void

    init(_ tokens: Tokens?, persist: @escaping (Tokens?) -> Void) {
        self.tokens = tokens
        self.persist = persist
    }

    /// A connect, or a disconnect (nil): whatever was in flight no longer counts.
    func replace(_ new: Tokens?) {
        generation += 1
        refreshing = nil
        tokens = new
        persist(new)
    }

    /// The same, only if nothing else replaced the tokens since `generation`.
    @discardableResult
    func replace(_ new: Tokens?, ifStill generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        replace(new)
        return true
    }

    /// Refresh with `exchange`, which trades the tokens held for new ones.
    /// The answer is kept only when the tokens are still the ones it started from.
    func refresh(_ exchange: @escaping @Sendable (Tokens) async throws -> Tokens) async throws -> Tokens {
        guard let start = tokens else { throw KeeperError.notConnected }
        let gen = generation
        let task: Task<Tokens, Error>
        if let running = refreshing, running.generation == gen {
            task = running.task
        } else {
            task = Task { try await exchange(start) }
            refreshing = (gen, task)
        }
        let result: Result<Tokens, Error>
        do { result = .success(try await task.value) } catch { result = .failure(error) }
        if refreshing?.generation == gen { refreshing = nil }
        guard gen == generation else { throw KeeperError.superseded }
        let fresh = try result.get()
        if tokens != fresh {
            tokens = fresh
            persist(fresh)
        }
        return fresh
    }
}
