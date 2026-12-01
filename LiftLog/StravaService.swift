import AuthenticationServices
import Combine
import Foundation
import UIKit

/// Strava, for posting a session. OAuth once, tokens in the Keychain,
/// refreshed when they lapse; then one call to create an activity and one
/// to update it if the session grows after posting.
///
/// The client ID and secret are pasted into Settings and kept in the Keychain
/// (the scheme environment in the Simulator), never in source or the bundle:
/// each lifter registers their own Strava API app. Strava's token exchange
/// needs the secret on the client, which is what their mobile guidance does
/// too — treat it as the dev-grade arrangement it is.
@MainActor
final class StravaService: ObservableObject {
    static let shared = StravaService()

    /// The connected athlete's name, or nil when not connected.
    @Published private(set) var athlete: String?
    @Published private(set) var isBusy = false
    /// A client ID and secret are on hand, from wherever.
    @Published private(set) var isConfigured = false

    private static let service = "com.liftlog.strava"
    private static let scope = "activity:write"

    nonisolated struct Tokens: Codable, Equatable, Sendable {
        var access: String
        var refresh: String
        var expiresAt: Date
        var athlete: String
    }

    enum StravaError: LocalizedError {
        case notConfigured, notConnected, cancelled, api(status: Int, message: String)
        /// The sign-in came back without permission to post: Strava lets the
        /// athlete untick "upload activities" on its consent page.
        case noWriteScope
        /// The refresh token was refused — access revoked on Strava's side.
        /// The dead tokens are cleared; only a new sign-in helps.
        case revoked
        /// The sign-in came back to the wrong place, or as the answer to
        /// another attempt: not trusted, nothing connected.
        case badCallback
        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Strava isn't set up: paste your API app's client ID and secret in Settings ▸ Strava."
            case .notConnected: return "Connect Strava in Settings first."
            case .cancelled: return "Strava sign-in was cancelled."
            case .noWriteScope:
                return "Strava didn't grant permission to upload activities. Connect again and leave that box ticked."
            case .revoked: return "Strava access was revoked — reconnect in Settings."
            case .badCallback: return "Strava's sign-in didn't come back as expected, so nothing was connected. Try connecting again."
            case .api(let status, let message):
                switch status {
                case 401: return "Strava rejected the connection — reconnect in Settings."
                case 409: return "Strava already has an activity at that time."
                case 429: return "Strava's rate limit — try again in a few minutes."
                default: return message.isEmpty ? "Strava \(status)." : "Strava \(status): \(message)"
                }
            }
        }
    }

    init() {
        athlete = keeper.tokens?.athlete
        isConfigured = Self.secret("STRAVA_CLIENT_ID") != nil && Self.secret("STRAVA_CLIENT_SECRET") != nil
    }

    var isConnected: Bool { keeper.tokens != nil }

    // MARK: - Configuration

    /// The API app's ID and secret, pasted in Settings. Keychain, like the
    /// Claude key; scheme environment variables are the Simulator fallback.
    func storeCredentials(id: String, secret: String) {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { Keychain.delete(account: "client_id", service: Self.service) }
        else { Keychain.set(id, account: "client_id", service: Self.service) }
        if secret.isEmpty { Keychain.delete(account: "client_secret", service: Self.service) }
        else { Keychain.set(secret, account: "client_secret", service: Self.service) }
        isConfigured = Self.secret("STRAVA_CLIENT_ID") != nil && Self.secret("STRAVA_CLIENT_SECRET") != nil
    }

    private static func secret(_ key: String) -> String? {
        let account = key == "STRAVA_CLIENT_ID" ? "client_id" : "client_secret"
        if let kept = Keychain.get(account: account, service: service), !kept.isEmpty { return kept }
        if let env = ProcessInfo.processInfo.environment[key], !env.isEmpty { return env }
        return nil
    }

    // MARK: - Tokens

    /// The tokens, held so that a refresh out on the network can't undo a
    /// disconnect or a new connection made meanwhile (`TokenKeeper`).
    /// Written through to the Keychain.
    private lazy var keeper = TokenKeeper<Tokens>(Self.storedTokens()) { [weak self] tokens in
        Self.storeTokens(tokens)
        self?.athlete = tokens?.athlete
    }

    private static func storedTokens() -> Tokens? {
        guard let raw = Keychain.get(account: "tokens", service: service),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    private static func storeTokens(_ tokens: Tokens?) {
        if let tokens, let data = try? JSONEncoder().encode(tokens),
           let raw = String(data: data, encoding: .utf8) {
            Keychain.set(raw, account: "tokens", service: service)
        } else {
            Keychain.delete(account: "tokens", service: service)
        }
    }

    /// Forget the tokens here and revoke them at Strava, so the app leaves
    /// the athlete's connected apps. The local forget doesn't wait on the
    /// network: offline, disconnecting still disconnects. A lapsed access
    /// token is refreshed first for the revoke — Strava refuses a dead one —
    /// and the refreshed tokens are never kept.
    func disconnect() {
        guard let current = keeper.tokens else { return }
        keeper.replace(nil)
        Task {
            var access = current.access
            if current.expiresAt.timeIntervalSinceNow <= 60,
               let fresh = try? await exchange(["grant_type": "refresh_token", "refresh_token": current.refresh]) {
                access = fresh.access
            }
            _ = try? await call("POST", URL(string: "https://www.strava.com/oauth/deauthorize")!,
                                form: ["access_token": access], token: nil)
        }
    }

    // MARK: - OAuth

    /// Open Strava's consent page in a sheet and trade the code for tokens.
    /// Each attempt carries its own random `state`; a callback that doesn't
    /// answer it, or doesn't come back to this app's redirect, is refused.
    func connect() async throws {
        guard let id = Self.secret("STRAVA_CLIENT_ID"), Self.secret("STRAVA_CLIENT_SECRET") != nil else {
            throw StravaError.notConfigured
        }
        let state = StravaOAuth.newState()
        let url = StravaOAuth.authorizeURL(clientID: id, scope: Self.scope, state: state)
        let callback = try await WebAuth.run(url: url, scheme: "grepp", cancelled: StravaError.cancelled)
        let code: String
        do {
            code = try StravaOAuth.code(from: callback, expectedState: state, requiredScope: Self.scope)
        } catch StravaOAuth.CallbackError.denied {
            throw StravaError.cancelled
        } catch StravaOAuth.CallbackError.noWriteScope {
            // The consent page lets the athlete untick the upload permission; a
            // connection without it would only fail later, at the first post.
            throw StravaError.noWriteScope
        } catch {
            throw StravaError.badCallback
        }
        isBusy = true
        defer { isBusy = false }
        // Disconnecting (or connecting again) while the code is traded wins:
        // these tokens are then not kept. Otherwise they're the newest
        // connection, and any refresh still out for older tokens is dropped.
        let generation = keeper.generation
        let fresh = try await exchange(["grant_type": "authorization_code", "code": code])
        guard keeper.replace(fresh, ifStill: generation) else { throw StravaError.cancelled }
    }

    /// A valid access token, refreshed first if it has lapsed.
    private func accessToken(retry: Bool = true) async throws -> String {
        guard let current = keeper.tokens else { throw StravaError.notConnected }
        if current.expiresAt.timeIntervalSinceNow > 60 { return current.access }
        let generation = keeper.generation
        do {
            let fresh = try await keeper.refresh { [weak self] old in
                guard let self else { throw StravaError.notConnected }
                var refreshed = try await self.exchange(["grant_type": "refresh_token", "refresh_token": old.refresh])
                refreshed.athlete = old.athlete   // a refresh doesn't return the athlete
                return refreshed
            }
            return fresh.access
        } catch TokenKeeper<Tokens>.KeeperError.superseded where retry {
            // Disconnected or reconnected meanwhile: ask what's held now.
            return try await accessToken(retry: false)
        } catch TokenKeeper<Tokens>.KeeperError.superseded, TokenKeeper<Tokens>.KeeperError.notConnected {
            throw StravaError.notConnected
        } catch StravaError.api(let status, _) where status == 400 || status == 401 {
            // A refused refresh token means access was revoked on Strava (or
            // the API app deleted): it won't work again, so drop it and say so
            // — unless a new connection has replaced it meanwhile.
            keeper.replace(nil, ifStill: generation)
            throw StravaError.revoked
        }
    }

    private func exchange(_ params: [String: String]) async throws -> Tokens {
        guard let id = Self.secret("STRAVA_CLIENT_ID"), let secret = Self.secret("STRAVA_CLIENT_SECRET") else {
            throw StravaError.notConfigured
        }
        var all = params
        all["client_id"] = id
        all["client_secret"] = secret
        let json = try await call("POST", URL(string: "https://www.strava.com/oauth/token")!, form: all, token: nil)
        guard let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String,
              let expires = json["expires_at"] as? Double else {
            throw StravaError.api(status: 0, message: "unexpected token response")
        }
        let who = json["athlete"] as? [String: Any]
        let name = [who?["firstname"] as? String, who?["lastname"] as? String]
            .compactMap { $0 }.joined(separator: " ")
        return Tokens(access: access, refresh: refresh,
                      expiresAt: Date(timeIntervalSince1970: expires), athlete: name)
    }

    // MARK: - Activities

    /// Create the activity; returns Strava's id for it.
    func post(name: String, description: String, start: Date, elapsed: TimeInterval) async throws -> Int {
        isBusy = true
        defer { isBusy = false }
        let token = try await accessToken()
        let json = try await call("POST", URL(string: "https://www.strava.com/api/v3/activities")!, form: [
            "name": name,
            "sport_type": StravaPost.sportType,
            "start_date_local": Self.iso(start),
            "elapsed_time": String(Int(elapsed)),
            "description": description,
        ], token: token)
        guard let id = json["id"] as? Int ?? (json["id"] as? Double).map(Int.init) else {
            throw StravaError.api(status: 0, message: "no activity id in reply")
        }
        return id
    }

    /// The session grew after posting: update what's there rather than post twice.
    func update(id: Int, name: String, description: String) async throws {
        isBusy = true
        defer { isBusy = false }
        let token = try await accessToken()
        _ = try await call("PUT", URL(string: "https://www.strava.com/api/v3/activities/\(id)")!,
                           form: ["name": name, "description": description], token: token)
    }

    // MARK: - HTTP

    private func call(_ method: String, _ url: URL, form: [String: String], token: String?) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        var body = URLComponents()
        body.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        // A form body escapes "+" as a space unless it's encoded as %2B.
        request.httpBody = body.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw StravaError.api(status: 0, message: "not HTTP") }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(http.statusCode) else {
            let message = json["message"] as? String ?? ""
            throw StravaError.api(status: http.statusCode, message: message)
        }
        return json
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: date)
    }
}

/// The system sign-in sheet, wrapped for async/await. Strava and Google
/// Drive sign in through it.
enum WebAuth {
    /// Held while the sheet is up: a session nothing retains can be torn
    /// down under the user.
    @MainActor private static var current: ASWebAuthenticationSession?

    @MainActor
    static func run(url: URL, scheme: String, cancelled: Error) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { callback, error in
                Task { @MainActor in current = nil }
                if let callback { continuation.resume(returning: callback) }
                else { continuation.resume(throwing: cancelled) }
            }
            session.presentationContextProvider = Anchor.shared
            session.prefersEphemeralWebBrowserSession = false
            current = session
            session.start()
        }
    }

    /// Where the sheet is presented from: the key window.
    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        static let shared = Anchor()
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let key = scenes.compactMap(\.keyWindow).first { return key }
            // The sheet is only ever asked for from a button on screen, so a
            // window exists; without one there is nothing to present from anyway.
            guard let window = scenes.flatMap(\.windows).first else {
                preconditionFailure("Sign-in needs a window")
            }
            return window
        }
    }
}
