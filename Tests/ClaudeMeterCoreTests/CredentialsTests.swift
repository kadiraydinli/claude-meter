import XCTest
@testable import ClaudeMeterCore

final class CredentialsTests: XCTestCase {

    // MARK: - accountEmail(configURL:)

    func testReadsEmailFromClaudeJSON() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let p = dir.appendingPathComponent(".claude.json")
        try #"{"oauthAccount":{"emailAddress":"a@b.c"}}"#.write(to: p, atomically: true, encoding: .utf8)

        XCTAssertEqual(Credentials.accountEmail(configURL: p), "a@b.c")
        XCTAssertNil(Credentials.accountEmail(configURL: dir.appendingPathComponent("missing.json")))
    }

    func testBadJSONOrShapeIsNil() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let p = dir.appendingPathComponent(".claude.json")
        try "nope".write(to: p, atomically: true, encoding: .utf8)
        XCTAssertNil(Credentials.accountEmail(configURL: p))
        try #"{"other":1}"#.write(to: p, atomically: true, encoding: .utf8)
        XCTAssertNil(Credentials.accountEmail(configURL: p))
    }
}
