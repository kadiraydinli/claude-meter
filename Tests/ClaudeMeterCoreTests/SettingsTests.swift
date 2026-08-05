import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/settings.rs (#[cfg(test)] mod tests),
// adapted to UserDefaults-backed storage instead of a JSON file.
final class SettingsTests: XCTestCase {

    let suiteName = "test-claudemeter"
    var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - clampSecs

    func testClampsToAllowed() {
        XCTAssertEqual(SettingsStore.clampSecs(45), 60)
        XCTAssertEqual(SettingsStore.clampSecs(300), 300)
        XCTAssertEqual(SettingsStore.clampSecs(9999), 600)
        XCTAssertEqual(SettingsStore.clampSecs(0), 60)
    }

    // MARK: - clampLang

    func testLangClampsToAllowed() {
        XCTAssertEqual(SettingsStore.clampLang("tr"), "tr")
        XCTAssertEqual(SettingsStore.clampLang("en"), "en")
        XCTAssertEqual(SettingsStore.clampLang("de"), "auto")
        XCTAssertEqual(SettingsStore.clampLang(""), "auto")
    }

    // MARK: - load/save roundtrip

    func testRoundtripAndDefault() {
        let loaded = SettingsStore.load(defaults: defaults)
        XCTAssertEqual(loaded.refreshSecs, 300) // missing keys -> default 5 min
        XCTAssertEqual(loaded.lang, "auto")

        SettingsStore.save(AppSettings(refreshSecs: 120, lang: "tr"), defaults: defaults)
        let reloaded = SettingsStore.load(defaults: defaults)
        XCTAssertEqual(reloaded.refreshSecs, 120)
        XCTAssertEqual(reloaded.lang, "tr")
    }

    func testLegacy30SecondSettingSnapsToCurrentFloor() {
        defaults.set(30, forKey: "refreshSecs")
        XCTAssertEqual(SettingsStore.load(defaults: defaults).refreshSecs, 60)
    }
}
