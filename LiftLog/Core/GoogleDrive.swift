import Foundation
import CryptoKit

/// Google's OAuth sign-in for Drive, the parts that need no network: the
/// consent URL with PKCE and a fresh `state` per attempt, and the checks on
/// what comes back. An iOS OAuth client has no secret; PKCE is what ties the
/// code to this attempt.
///
/// The only scope asked for is `drive.file`: Grepp sees the files it made
/// (the `Grepp` folder and what's in it) and nothing else in the Drive.
enum GoogleOAuth {
    static let scope = "https://www.googleapis.com/auth/drive.file"
    static let authorizeEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    enum CallbackError: Error, Equatable {
        /// Not the redirect this app asked for.
        case wrongDestination
        /// No `state`, or another attempt's: not the answer to this sign-in.
        case stateMismatch
        /// The person said no, or the page came back without a code.
        case denied
        /// Signed in, but Drive access was unticked on the consent page.
        case noDriveScope
    }

    /// `1234-abc.apps.googleusercontent.com` → `com.googleusercontent.apps.1234-abc`:
    /// the custom scheme Google gives an iOS client for its redirect.
    static func redirectScheme(clientID: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.hasSuffix(suffix) else { return nil }
        let name = id.dropLast(suffix.count)
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        return "com.googleusercontent.apps." + name
    }

    static func redirectURI(clientID: String) -> String? {
        redirectScheme(clientID: clientID).map { $0 + ":/oauth2redirect" }
    }

    /// 32 random bytes, URL-safe base64 without padding: a `state`, or a PKCE
    /// code verifier (43 characters, inside the 43–128 RFC 7636 allows).
    static func randomToken() -> String {
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
        return base64URL(Data(bytes))
    }

    /// The S256 challenge for a verifier.
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func authorizeURL(clientID: String, state: String, verifier: String) -> URL? {
        guard let redirect = redirectURI(clientID: clientID) else { return nil }
        var parts = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            .init(name: "client_id", value: clientID.trimmingCharacters(in: .whitespacesAndNewlines)),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scope),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge(for: verifier)),
            .init(name: "code_challenge_method", value: "S256"),
            // A refresh token, so the log syncs without signing in every hour.
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        return parts.url
    }

    /// The authorization code from Google's redirect, once the redirect is
    /// this app's own, answers this attempt's `state`, and grants Drive.
    static func code(from callback: URL, clientID: String, expectedState: String) throws -> String {
        guard let redirect = redirectURI(clientID: clientID),
              let expected = URLComponents(string: redirect),
              let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == expected.scheme?.lowercased(),
              (parts.host ?? "").isEmpty,
              parts.path == expected.path
        else { throw CallbackError.wrongDestination }
        let items = parts.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let state = value("state"), !expectedState.isEmpty, constantTimeEqual(state, expectedState) else {
            throw CallbackError.stateMismatch
        }
        if value("error") != nil { throw CallbackError.denied }
        guard let code = value("code"), !code.isEmpty else { throw CallbackError.denied }
        // Google lists granted scopes space-separated; the Drive one may be
        // unticked on the consent page.
        if let granted = value("scope"), !granted.split(separator: " ").contains(Substring(scope)) {
            throw CallbackError.noDriveScope
        }
        return code
    }

    /// Whether a token response's `scope` still includes Drive.
    static func grantsDrive(_ scopes: String?) -> Bool {
        guard let scopes else { return true }   // omitted means as asked
        return scopes.split(separator: " ").contains(Substring(scope))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Where Grepp's files are in Google Drive, the same on iPhone and Android:
/// a folder named `Grepp` at the top of My Drive, and each file at its path
/// inside it (`training.md`; `notes/goals.md` is a `notes` folder in it).
/// Drive allows two files with one name in a folder; when there are, the
/// oldest is the one, so every device settles on the same file.
enum DriveLayout {
    static let rootFolder = "Grepp"
    static let folderType = "application/vnd.google-apps.folder"
    static let fileType = "text/markdown"

    /// A path's parts: folders, then the file's name. Empty for an unusable path.
    static func components(of path: String) -> [String] {
        let dest = FileDestination(backend: .drive, path: path)
        guard dest.isValid else { return [] }
        return dest.path.split(separator: "/").map(String.init)
    }

    /// A Drive search for `name` in the folder `parent` (`root` for the top
    /// of My Drive): folders only, or files that aren't folders.
    static func query(name: String, parent: String, folder: Bool) -> String {
        let type = folder ? "mimeType = '\(folderType)'" : "mimeType != '\(folderType)'"
        return "name = '\(escape(name))' and '\(escape(parent))' in parents and \(type) and trashed = false"
    }

    /// Drive's query strings quote with `'` and escape with `\`.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    struct Item: Equatable, Decodable {
        var id: String
        var createdTime: String?
    }

    /// The one of several same-named items every device picks: the oldest,
    /// and by id when two were made in the same instant.
    static func pick(_ items: [Item]) -> Item? {
        items.min { a, b in
            let x = a.createdTime ?? "", y = b.createdTime ?? ""
            return x == y ? a.id < b.id : x < y
        }
    }
}
