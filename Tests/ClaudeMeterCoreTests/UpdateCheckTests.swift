import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/update.rs (#[cfg(test)] mod tests).
final class UpdateCheckTests: XCTestCase {

    // MARK: - isNewer

    func testNewerVersionsAreDetected() {
        XCTAssertTrue(UpdateCheck.isNewer(remote: "v0.2.0", current: "0.1.0"))
        XCTAssertTrue(UpdateCheck.isNewer(remote: "1.0.0", current: "0.9.9"))
        XCTAssertTrue(UpdateCheck.isNewer(remote: "v0.1.1", current: "0.1.0"))
    }

    func testEqualOrOlderIsNotNewer() {
        XCTAssertFalse(UpdateCheck.isNewer(remote: "v0.1.0", current: "0.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer(remote: "0.0.9", current: "0.1.0"))
    }

    func testGarbageIsNeverNewer() {
        XCTAssertFalse(UpdateCheck.isNewer(remote: "nightly", current: "0.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer(remote: "", current: "0.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer(remote: "v1.2.3", current: "not-a-version"))
    }

    // MARK: - apiURL

    func testApiURLUsesDefaultWhenEnvUnset() {
        unsetenv("CLAUDEMETER_RELEASES_API")
        XCTAssertEqual(
            UpdateCheck.apiURL(),
            URL(string: "https://api.github.com/repos/kadiraydinli/claude-meter/releases/latest")!
        )
    }

    func testApiURLHonorsEnvOverride() {
        setenv("CLAUDEMETER_RELEASES_API", "http://127.0.0.1:8765/latest.json", 1)
        defer { unsetenv("CLAUDEMETER_RELEASES_API") }
        XCTAssertEqual(
            UpdateCheck.apiURL(),
            URL(string: "http://127.0.0.1:8765/latest.json")!
        )
    }

    func testApiURLIgnoresInvalidEnvValue() {
        setenv("CLAUDEMETER_RELEASES_API", "", 1)
        defer { unsetenv("CLAUDEMETER_RELEASES_API") }
        XCTAssertEqual(
            UpdateCheck.apiURL(),
            URL(string: "https://api.github.com/repos/kadiraydinli/claude-meter/releases/latest")!
        )
    }
}
