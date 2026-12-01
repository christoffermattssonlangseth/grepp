import XCTest
@testable import LiftLogCore

/// A write settles only the iCloud conflict copies its content merged.
final class ConflictTokenTests: XCTestCase {
    private let a = ConflictToken.Copy(id: "/v/a@1", readable: true)
    private let b = ConflictToken.Copy(id: "/v/b@2", readable: true)
    private let bad = ConflictToken.Copy(id: "/v/bad@3", readable: false)

    func testOnlyMergedCopiesAreSettled() {
        let token = ConflictToken.make(modified: 100, copies: [a, bad])
        XCTAssertEqual(ConflictToken.resolvable([a, bad], token: token), [a])
        XCTAssertFalse(ConflictToken.mayClearVersions([a, bad], token: token),
                       "clearing other versions would delete the unreadable copy")
    }

    func testACopyThatArrivedAfterTheReadSurvives() {
        let token = ConflictToken.make(modified: 100, copies: [a])
        XCTAssertEqual(ConflictToken.resolvable([a, b], token: token), [a])
        XCTAssertFalse(ConflictToken.mayClearVersions([a, b], token: token))
    }

    func testACopyUnreadableAtTheReadIsNotSettledOnceReadable() {
        let token = ConflictToken.make(modified: 100, copies: [bad])
        let nowReadable = ConflictToken.Copy(id: bad.id, readable: true)
        XCTAssertEqual(ConflictToken.resolvable([nowReadable], token: token), [], "its lines were never merged")
    }

    func testACopyMergedButUnreadableAtTheWriteIsKept() {
        let token = ConflictToken.make(modified: 100, copies: [a])
        let gone = ConflictToken.Copy(id: a.id, readable: false)
        XCTAssertEqual(ConflictToken.resolvable([gone], token: token), [])
    }

    func testAllMergedClearsVersions() {
        let token = ConflictToken.make(modified: 100, copies: [b, a])
        XCTAssertEqual(Set(ConflictToken.resolvable([a, b], token: token).map(\.id)), [a.id, b.id])
        XCTAssertTrue(ConflictToken.mayClearVersions([a, b], token: token))
        XCTAssertTrue(ConflictToken.mayClearVersions([], token: ConflictToken.make(modified: 1, copies: [])))
    }

    func testTokenChangesWithTheCopiesAndTheirReadability() {
        let plain = ConflictToken.make(modified: 100, copies: [])
        XCTAssertEqual(plain, "100")
        XCTAssertNotEqual(ConflictToken.make(modified: 100, copies: [a]), plain)
        XCTAssertNotEqual(ConflictToken.make(modified: 100, copies: [a]), ConflictToken.make(modified: 100, copies: [b]))
        XCTAssertNotEqual(ConflictToken.make(modified: 100, copies: [bad]),
                          ConflictToken.make(modified: 100, copies: [.init(id: bad.id, readable: true)]))
        XCTAssertEqual(ConflictToken.make(modified: 100, copies: [a, b]), ConflictToken.make(modified: 100, copies: [b, a]))
    }

    func testIdsWithSeparatorsSurvive() {
        let odd = ConflictToken.Copy(id: "/v/x|r:y%7C@4", readable: true)
        let token = ConflictToken.make(modified: 1, copies: [odd, bad])
        XCTAssertEqual(ConflictToken.merged(in: token), [odd.id])
    }

    func testAnOldTokenSettlesNothing() {
        XCTAssertEqual(ConflictToken.resolvable([a], token: "1700000000000+1@1700000000000"), [])
        XCTAssertEqual(ConflictToken.resolvable([a], token: ""), [])
    }
}
