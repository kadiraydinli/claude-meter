import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/credentials.rs (#[cfg(test)] mod tests).
final class CredentialsTests: XCTestCase {

    // MARK: - parseAccessToken

    func testParsesTokenFromCredentialsJSON() {
        let raw = #"{"claudeAiOauth":{"accessToken":"sk-ant-oat01-abc","refreshToken":"r","expiresAt":1}}"#
        XCTAssertEqual(Credentials.parseAccessToken(raw), "sk-ant-oat01-abc")
    }

    func testBadJSONOrShapeIsNil() {
        XCTAssertNil(Credentials.parseAccessToken("nope"))
        XCTAssertNil(Credentials.parseAccessToken(#"{"other":1}"#))
    }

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
}
