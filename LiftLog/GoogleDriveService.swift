import Combine
import Foundation

/// The Google account the log is kept in, when it lives in Google Drive.
///
/// Sign-in is the system sheet with Google's consent page, PKCE and a fresh
/// `state` each time; the tokens are kept in the Keychain and refreshed when
/// they lapse, through `TokenKeeper`, so a sign-out during a refresh stays
/// signed out. The only access asked for is `drive.file`: the files Grepp
/// made, and nothing else in the Drive.
///
/// The OAuth client ID is the app's, not the lifter's: `GoogleClientID` in
/// Info.plist (or the `GOOGLE_CLIENT_ID` scheme environment in the
/// Simulator). Client IDs aren't secrets; an iOS client has no secret at all.
@MainActor
final class GoogleDrive: ObservableObject {
    static let shared = GoogleDrive()

    /// The signed-in account's email, or nil when signed out.
    @Published private(set) var email: String?
    /// The signed-in account's Drive id (`permissionId`): what the log's
    /// cache and queue are kept under, so another account never gets them.
    @Published private(set) var account: String?
    @Published private(set) var isBusy = false

    private static let service = "com.liftlog.google"

    nonisolated struct Tokens: Codable, Equatable, Sendable {
        var access: String
        var refresh: String
        var expiresAt: Date
        var account: String
        var email: String
    }

    enum DriveError: LocalizedError, Equatable {
        case notConfigured, notSignedIn, cancelled, badCallback, noDriveScope, revoked
        /// Written by someone else since the read.
        case stale
        /// The file's bytes aren't UTF-8 text.
        case notText(String)
        case api(status: Int, message: String)

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Google Drive isn't set up in this build of Grepp."
            case .notSignedIn: return "Sign in to Google Drive in Settings."
            case .cancelled: return "Sign-in was cancelled."
            case .badCallback: return "Google's sign-in didn't come back as expected. Try again."
            case .noDriveScope: return "Grepp needs permission to keep its files in your Drive. Sign in again and leave that box ticked."
            case .revoked: return "Google Drive access was removed. Sign in again in Settings."
            case .stale: return "The file changed on another device. Reloading and trying again."
            case .notText(let path): return "\(path) in Google Drive isn't UTF-8 text, so it wasn't read and nothing will be saved over it. Re-save it as UTF-8."
            case .api(let status, let message): return "Google Drive \(status): \(message)"
            }
        }
    }

    private init() {
        email = keeper.tokens?.email
        account = keeper.tokens?.account
    }

    /// The app's OAuth client ID, when this build has one.
    static var clientID: String? {
        let env = ProcessInfo.processInfo.environment["GOOGLE_CLIENT_ID"]
        let plist = Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String
        return [env, plist].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { GoogleOAuth.redirectScheme(clientID: $0) != nil }
    }

    static var isConfigured: Bool { clientID != nil }

    var isSignedIn: Bool { keeper.tokens != nil }

    // MARK: - Tokens

    private lazy var keeper = TokenKeeper<Tokens>(Self.storedTokens()) { [weak self] tokens in
        Self.storeTokens(tokens)
        self?.email = tokens?.email
        self?.account = tokens?.account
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

    // MARK: - Sign in and out

    /// Open Google's consent page in the system sheet, trade the code for
    /// tokens, and ask Drive which account this is.
    func signIn() async throws {
        guard let id = Self.clientID, let scheme = GoogleOAuth.redirectScheme(clientID: id),
              let redirect = GoogleOAuth.redirectURI(clientID: id) else { throw DriveError.notConfigured }
        let state = GoogleOAuth.randomToken()
        let verifier = GoogleOAuth.randomToken()
        guard let url = GoogleOAuth.authorizeURL(clientID: id, state: state, verifier: verifier) else {
            throw DriveError.notConfigured
        }
        let callback = try await WebAuth.run(url: url, scheme: scheme, cancelled: DriveError.cancelled)
        let code: String
        do {
            code = try GoogleOAuth.code(from: callback, clientID: id, expectedState: state)
        } catch GoogleOAuth.CallbackError.denied {
            throw DriveError.cancelled
        } catch GoogleOAuth.CallbackError.noDriveScope {
            throw DriveError.noDriveScope
        } catch {
            throw DriveError.badCallback
        }
        isBusy = true
        defer { isBusy = false }
        let generation = keeper.generation
        let json = try await Self.token([
            "client_id": id, "code": code, "code_verifier": verifier,
            "grant_type": "authorization_code", "redirect_uri": redirect,
        ])
        guard GoogleOAuth.grantsDrive(json["scope"] as? String) else { throw DriveError.noDriveScope }
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String else {
            throw DriveError.api(status: 0, message: "unexpected token response")
        }
        let expires = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
        let who = try await Self.about(access: access)
        let tokens = Tokens(access: access, refresh: refresh, expiresAt: expires, account: who.account, email: who.email)
        // Signing out (or in again) while this was out wins.
        guard keeper.replace(tokens, ifStill: generation) else { throw DriveError.cancelled }
    }

    /// Forget the tokens here and revoke them at Google, so Grepp leaves the
    /// account's connected apps. Doesn't wait on the network. The files stay
    /// in the Drive.
    func signOut() {
        guard let current = keeper.tokens else { return }
        keeper.replace(nil)
        Task {
            var request = URLRequest(url: GoogleOAuth.revokeEndpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.form(["token": current.refresh])
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    /// A valid access token for `account`, refreshed first if it has lapsed
    /// (or `force`d, after Drive refused it). Throws when the account signed
    /// in now isn't that one: a queue is never sent to another Drive.
    func accessToken(for account: String, force: Bool = false, retry: Bool = true) async throws -> String {
        guard let current = keeper.tokens else { throw DriveError.notSignedIn }
        guard current.account == account else { throw DriveError.notSignedIn }
        if !force, current.expiresAt.timeIntervalSinceNow > 60 { return current.access }
        guard let id = Self.clientID else { throw DriveError.notConfigured }
        let generation = keeper.generation
        do {
            let fresh = try await keeper.refresh { old in
                let json = try await Self.token(["client_id": id, "grant_type": "refresh_token", "refresh_token": old.refresh])
                guard let access = json["access_token"] as? String else {
                    throw DriveError.api(status: 0, message: "unexpected token response")
                }
                var new = old
                new.access = access
                // Google rotates refresh tokens only sometimes.
                if let refresh = json["refresh_token"] as? String { new.refresh = refresh }
                new.expiresAt = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
                return new
            }
            return fresh.access
        } catch TokenKeeper<Tokens>.KeeperError.superseded where retry {
            return try await accessToken(for: account, force: false, retry: false)
        } catch TokenKeeper<Tokens>.KeeperError.superseded, TokenKeeper<Tokens>.KeeperError.notConnected {
            throw DriveError.notSignedIn
        } catch DriveError.api(let status, _) where status == 400 || status == 401 {
            // `invalid_grant`: access was removed in the Google account, or a
            // test-mode grant ran out. It won't work again.
            keeper.replace(nil, ifStill: generation)
            throw DriveError.revoked
        }
    }

    // MARK: - HTTP

    private nonisolated static func form(_ params: [String: String]) -> Data? {
        var body = URLComponents()
        body.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        // A form body escapes "+" as a space unless it's encoded as %2B.
        return body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
    }

    private nonisolated static func token(_ params: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: GoogleOAuth.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(params)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw DriveError.api(status: status, message: json["error_description"] as? String ?? json["error"] as? String ?? "")
        }
        return json
    }

    private nonisolated static func about(access: String) async throws -> (account: String, email: String) {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(permissionId,emailAddress)")!)
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(status), let user = json["user"] as? [String: Any],
              let id = user["permissionId"] as? String, !id.isEmpty else {
            throw DriveError.api(status: status, message: "couldn't read the account")
        }
        return (id, user["emailAddress"] as? String ?? "")
    }
}

/// A file in the `Grepp` folder of a Google Drive (`DriveLayout`). Same
/// contract as GitHub and iCloud: a whole-file read with a version, and a
/// write that is refused when the file has changed since that version.
///
/// Drive has no conditional write, so the check is the file's `version`
/// read just before the upload: a write from another device in the
/// moment between the two isn't caught. Every write is still a merge onto
/// the freshest content (`Store.push`), so that window is one lift wide.
nonisolated struct GoogleDriveBackend: LogBackend {
    var account: String
    var path: String

    typealias DriveError = GoogleDrive.DriveError

    private static let api = "https://www.googleapis.com/drive/v3/files"
    private static let upload = "https://www.googleapis.com/upload/drive/v3/files"

    private struct FileMeta: Decodable {
        var id: String
        var createdTime: String?
        var version: String?
    }

    private struct FileList: Decodable { var files: [FileMeta] }

    func fetch() async throws -> LogFile? {
        guard let file = try await find(create: false) else { return nil }
        // The version came with the lookup, before the download: should the
        // file change between the two, the version is the older one and the
        // next write is refused, not lost.
        guard let version = file.version else { throw DriveError.api(status: 0, message: "no version for \(path)") }
        let data = try await request("GET", url("\(Self.api)/\(file.id)", ["alt": "media"]))
        guard let content = String(data: data, encoding: .utf8) else { throw DriveError.notText(path) }
        return LogFile(content: content, version: version)
    }

    @discardableResult
    func put(content: String, version: String?, message: String) async throws -> String? {
        let parts = DriveLayout.components(of: path)
        guard let name = parts.last else { throw DriveError.api(status: 0, message: "no file path") }
        let parent = try await folder(parts.dropLast(), create: true)!
        let existing = try await item(named: name, in: parent, folder: false)
        guard let version else {
            // A create: the read found nothing. If something is here now,
            // another device made it meanwhile.
            if existing != nil { throw DriveError.stale }
            return try await create(name: name, parent: parent, content: content)
        }
        guard let existing else { throw DriveError.stale }
        let meta: FileMeta = try await json("GET", url("\(Self.api)/\(existing.id)", ["fields": "id,version"]))
        guard meta.version == version else { throw DriveError.stale }
        let updated: FileMeta = try await json("PATCH", url("\(Self.upload)/\(existing.id)",
                                                            ["uploadType": "media", "fields": "id,version"]),
                                               body: Data(content.utf8), type: "\(DriveLayout.fileType); charset=utf-8")
        return updated.version
    }

    // MARK: - Finding things

    /// The file, or nil when it (or a folder above it) isn't there.
    private func find(create: Bool) async throws -> FileMeta? {
        let parts = DriveLayout.components(of: path)
        guard let name = parts.last else { return nil }
        guard let parent = try await folder(parts.dropLast(), create: create) else { return nil }
        return try await item(named: name, in: parent, folder: false)
    }

    /// The `Grepp` folder, then each folder of `path` inside it; made when
    /// missing and `create`, else nil.
    private func folder(_ path: ArraySlice<String>, create: Bool) async throws -> String? {
        var parent = "root"
        for name in [DriveLayout.rootFolder] + path {
            if let found = try await item(named: name, in: parent, folder: true) {
                parent = found.id
            } else if create {
                parent = try await makeFolder(name: name, parent: parent)
            } else {
                return nil
            }
        }
        return parent
    }

    private func item(named name: String, in parent: String, folder: Bool) async throws -> FileMeta? {
        let list: FileList = try await json("GET", url(Self.api, [
            "q": DriveLayout.query(name: name, parent: parent, folder: folder),
            "fields": "files(id,createdTime,version)",
            "spaces": "drive",
            "pageSize": "100",
        ]))
        let pick = DriveLayout.pick(list.files.map { DriveLayout.Item(id: $0.id, createdTime: $0.createdTime) })
        return list.files.first { $0.id == pick?.id }
    }

    private func makeFolder(name: String, parent: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: [
            "name": name, "mimeType": DriveLayout.folderType, "parents": [parent],
        ])
        let made: FileMeta = try await json("POST", url(Self.api, ["fields": "id"]), body: body, type: "application/json")
        return made.id
    }

    private func create(name: String, parent: String, content: String) async throws -> String? {
        let boundary = "grepp-" + UUID().uuidString
        let meta = try JSONSerialization.data(withJSONObject: [
            "name": name, "mimeType": DriveLayout.fileType, "parents": [parent],
        ])
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(meta)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(DriveLayout.fileType); charset=utf-8\r\n\r\n".utf8))
        body.append(Data(content.utf8))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let made: FileMeta = try await json("POST", url(Self.upload, ["uploadType": "multipart", "fields": "id,version"]),
                                            body: body, type: "multipart/related; boundary=\(boundary)")
        return made.version
    }

    // MARK: - HTTP

    private func url(_ base: String, _ query: [String: String]) -> URL {
        var parts = URLComponents(string: base)!
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // `+` in a query value is read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    private func json<T: Decodable>(_ method: String, _ url: URL, body: Data? = nil, type: String? = nil) async throws -> T {
        let data = try await request(method, url, body: body, type: type)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw DriveError.api(status: 0, message: "couldn't read Drive's response") }
    }

    /// One call, with the account's token. A refused token is refreshed and
    /// the call made once more.
    private func request(_ method: String, _ url: URL, body: Data? = nil, type: String? = nil) async throws -> Data {
        var force = false
        while true {
            let token = try await GoogleDrive.shared.accessToken(for: account, force: force)
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
            request.httpBody = body
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, !force { force = true; continue }
            guard (200..<300).contains(status) else {
                let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                let message = (json["error"] as? [String: Any])?["message"] as? String ?? ""
                throw DriveError.api(status: status, message: message)
            }
            return data
        }
    }
}
