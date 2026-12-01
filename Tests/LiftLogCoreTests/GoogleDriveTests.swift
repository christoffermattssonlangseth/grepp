import XCTest
@testable import LiftLogCore

final class GoogleDriveTests: XCTestCase {
    let clientID = "1234-abc.apps.googleusercontent.com"

    // MARK: - Redirect

    func testRedirectIsTheReversedClientID() {
        XCTAssertEqual(GoogleOAuth.redirectScheme(clientID: clientID), "com.googleusercontent.apps.1234-abc")
        XCTAssertEqual(GoogleOAuth.redirectURI(clientID: " \(clientID)\n"), "com.googleusercontent.apps.1234-abc:/oauth2redirect")
    }

    func testNoRedirectForSomethingThatIsntAnIOSClientID() {
        XCTAssertNil(GoogleOAuth.redirectScheme(clientID: ""))
        XCTAssertNil(GoogleOAuth.redirectScheme(clientID: ".apps.googleusercontent.com"))
        XCTAssertNil(GoogleOAuth.redirectScheme(clientID: "abc.example.com"))
        XCTAssertNil(GoogleOAuth.redirectScheme(clientID: "a/b.apps.googleusercontent.com"))
    }

    // MARK: - Consent URL

    func testAuthorizeURLAsksOnlyForDriveFileWithPKCE() throws {
        let url = try XCTUnwrap(GoogleOAuth.authorizeURL(clientID: clientID, state: "s1", verifier: "v1"))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(items["scope"], "https://www.googleapis.com/auth/drive.file")
        XCTAssertEqual(items["state"], "s1")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], GoogleOAuth.challenge(for: "v1"))
        XCTAssertEqual(items["redirect_uri"], "com.googleusercontent.apps.1234-abc:/oauth2redirect")
        XCTAssertEqual(items["access_type"], "offline")
    }

    func testChallengeIsRFC7636() {
        // The example in RFC 7636, appendix B.
        XCTAssertEqual(GoogleOAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testRandomTokensAreLongEnoughAndDiffer() {
        let a = GoogleOAuth.randomToken(), b = GoogleOAuth.randomToken()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.count, 43)
        XCTAssertTrue(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }

    // MARK: - Callback

    private func callback(_ query: String) -> URL {
        URL(string: "com.googleusercontent.apps.1234-abc:/oauth2redirect?\(query)")!
    }

    func testCodeFromAGoodCallback() throws {
        let code = try GoogleOAuth.code(from: callback("state=s1&code=4/xyz&scope=https://www.googleapis.com/auth/drive.file"),
                                        clientID: clientID, expectedState: "s1")
        XCTAssertEqual(code, "4/xyz")
    }

    func testAnotherAttemptsStateIsRefused() {
        XCTAssertThrowsError(try GoogleOAuth.code(from: callback("state=s2&code=c"), clientID: clientID, expectedState: "s1")) {
            XCTAssertEqual($0 as? GoogleOAuth.CallbackError, .stateMismatch)
        }
        XCTAssertThrowsError(try GoogleOAuth.code(from: callback("code=c"), clientID: clientID, expectedState: "s1")) {
            XCTAssertEqual($0 as? GoogleOAuth.CallbackError, .stateMismatch)
        }
    }

    func testAnotherRedirectIsRefused() {
        for url in ["grepp://localhost/strava?state=s1&code=c",
                    "com.googleusercontent.apps.other:/oauth2redirect?state=s1&code=c",
                    "com.googleusercontent.apps.1234-abc://evil/oauth2redirect?state=s1&code=c",
                    "com.googleusercontent.apps.1234-abc:/elsewhere?state=s1&code=c"] {
            XCTAssertThrowsError(try GoogleOAuth.code(from: URL(string: url)!, clientID: clientID, expectedState: "s1"), url) {
                XCTAssertEqual($0 as? GoogleOAuth.CallbackError, .wrongDestination, url)
            }
        }
    }

    func testDenialAndMissingDriveScope() {
        XCTAssertThrowsError(try GoogleOAuth.code(from: callback("state=s1&error=access_denied"), clientID: clientID, expectedState: "s1")) {
            XCTAssertEqual($0 as? GoogleOAuth.CallbackError, .denied)
        }
        XCTAssertThrowsError(try GoogleOAuth.code(from: callback("state=s1&code=c&scope=email"), clientID: clientID, expectedState: "s1")) {
            XCTAssertEqual($0 as? GoogleOAuth.CallbackError, .noDriveScope)
        }
        XCTAssertTrue(GoogleOAuth.grantsDrive(nil))
        XCTAssertTrue(GoogleOAuth.grantsDrive("openid https://www.googleapis.com/auth/drive.file"))
        XCTAssertFalse(GoogleOAuth.grantsDrive("https://www.googleapis.com/auth/drive.file.readonly"))
    }

    // MARK: - Layout

    func testPathComponents() {
        XCTAssertEqual(DriveLayout.components(of: "training.md"), ["training.md"])
        XCTAssertEqual(DriveLayout.components(of: "./notes//goals.md "), ["notes", "goals.md"])
        XCTAssertEqual(DriveLayout.components(of: "../training.md"), [])
        XCTAssertEqual(DriveLayout.components(of: ""), [])
    }

    func testQueryEscapesQuotesAndBackslashes() {
        XCTAssertEqual(DriveLayout.query(name: "Bob's \\ log.md", parent: "root", folder: false),
                       "name = 'Bob\\'s \\\\ log.md' and 'root' in parents and mimeType != 'application/vnd.google-apps.folder' and trashed = false")
        XCTAssertTrue(DriveLayout.query(name: "Grepp", parent: "root", folder: true)
            .contains("mimeType = 'application/vnd.google-apps.folder'"))
    }

    func testEveryDevicePicksTheOldestOfSameNamedFiles() {
        let items = [
            DriveLayout.Item(id: "b", createdTime: "2026-12-01T10:00:00.000Z"),
            DriveLayout.Item(id: "c", createdTime: "2026-11-30T10:00:00.000Z"),
            DriveLayout.Item(id: "a", createdTime: "2026-11-30T10:00:00.000Z"),
        ]
        XCTAssertEqual(DriveLayout.pick(items)?.id, "a")
        XCTAssertEqual(DriveLayout.pick(items.reversed())?.id, "a")
        XCTAssertNil(DriveLayout.pick([]))
    }

    // MARK: - Destinations

    func testDriveDestinationsAreKeptPerAccount() {
        let mine = FileDestination.drive(account: "111", path: "training.md")
        let theirs = FileDestination.drive(account: "222", path: "training.md")
        XCTAssertFalse(mine.sameFile(as: theirs))
        XCTAssertNotEqual(mine.key(.pending), theirs.key(.pending))
        XCTAssertFalse(mine.sameFile(as: .icloud(path: "training.md")))
        XCTAssertEqual(mine.place, "Google Drive · training.md")
        XCTAssertEqual(mine.branch, "")
        XCTAssertEqual(mine.repo, "")
    }

    func testDriveKeysRoundTrip() throws {
        let dest = FileDestination.drive(account: "0123", path: "notes/goals.md")
        let parsed = try XCTUnwrap(FileDestination.parse(key: dest.key(.brief)))
        XCTAssertEqual(parsed.destination, dest)
        XCTAssertEqual(parsed.kind, .brief)
    }
}
