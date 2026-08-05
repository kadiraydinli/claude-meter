import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/state.rs (refresh orchestration),
// covering only the pure/synchronous parts here — async plumbing (token fetch,
// network retry-once, timer loop) is exercised manually in Task 8.
final class StateControllerTests: XCTestCase {

    let suiteName = "test-claudemeter-state"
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

    // MARK: - mapError

    func testMapErrorUnauthorized() {
        XCTAssertEqual(StateController.mapError(.unauthorized), "unauthorized")
    }

    func testMapErrorHttpFormatsCode() {
        XCTAssertEqual(StateController.mapError(.http(429)), "http_429")
        XCTAssertEqual(StateController.mapError(.http(500)), "http_500")
    }

    func testMapErrorNetwork() {
        XCTAssertEqual(StateController.mapError(.network("timed out")), "network")
    }

    func testMapErrorParse() {
        XCTAssertEqual(StateController.mapError(.parse), "parse")
    }

    // MARK: - todayRows

    func testTodayRowsFiltersZeroUsageModels() {
        let byModel: [String: TokenUsage] = [
            "claude-sonnet-4": TokenUsage(input: 100, output: 50, cacheWrite: 0, cacheRead: 0),
            "<synthetic>": TokenUsage(input: 0, output: 0, cacheWrite: 0, cacheRead: 0),
        ]
        let (rows, _) = StateController.todayRows(from: byModel)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.model, "claude-sonnet-4")
    }

    func testTodayRowsSortsByCostDescending() {
        let byModel: [String: TokenUsage] = [
            "claude-haiku-4": TokenUsage(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0), // $1
            "claude-opus-4": TokenUsage(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0), // $5
            "claude-sonnet-4": TokenUsage(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0), // $3
        ]
        let (rows, _) = StateController.todayRows(from: byModel)
        XCTAssertEqual(rows.map(\.model), ["claude-opus-4", "claude-sonnet-4", "claude-haiku-4"])
    }

    func testTodayRowsTotalsFromCostCalculator() {
        let byModel: [String: TokenUsage] = [
            "claude-sonnet-4": TokenUsage(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0), // $3
            "claude-opus-4": TokenUsage(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0), // $5
        ]
        let (_, total) = StateController.todayRows(from: byModel)
        XCTAssertEqual(total, 8.0, accuracy: 0.0001)
    }

    func testTodayRowsKeepsUnknownModelWithZeroCostButShowsTokens() {
        let byModel: [String: TokenUsage] = [
            "some-unknown-model": TokenUsage(input: 100, output: 50, cacheWrite: 0, cacheRead: 0),
        ]
        let (rows, total) = StateController.todayRows(from: byModel)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.cost, 0)
        XCTAssertEqual(rows.first?.tokens, 150)
        XCTAssertEqual(total, 0)
    }

    func testTodayRowsTokensSumAllFourFields() {
        let byModel: [String: TokenUsage] = [
            "claude-sonnet-4": TokenUsage(input: 10, output: 20, cacheWrite: 30, cacheRead: 40),
        ]
        let (rows, _) = StateController.todayRows(from: byModel)
        XCTAssertEqual(rows.first?.tokens, 100)
    }

    // MARK: - throttle (injected clock)

    func testThrottleSuppressesSecondCallWithinWindow() {
        let base = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(StateController.shouldThrottle(now: base.addingTimeInterval(2), lastAttempt: base))
    }

    func testThrottleAllowsCallAfterWindow() {
        let base = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(StateController.shouldThrottle(now: base.addingTimeInterval(3), lastAttempt: base))
        XCTAssertFalse(StateController.shouldThrottle(now: base.addingTimeInterval(5), lastAttempt: base))
    }

    func testThrottleAllowsFirstCallWithNoPriorAttempt() {
        XCTAssertFalse(StateController.shouldThrottle(now: Date(), lastAttempt: nil))
    }

    // MARK: - init loads settings into payload
    // StateController is @MainActor (serializes refresh's throttle/token/payload
    // state across the timer loop, manual button, and popover-open triggers),
    // so any test touching an instance must itself run on the main actor.

    @MainActor
    func testInitLoadsSettingsIntoPayload() {
        SettingsStore.save(AppSettings(refreshSecs: 120, lang: "tr"), defaults: defaults)
        let controller = StateController(defaults: defaults, appVersion: "0.1.0")
        XCTAssertEqual(controller.payload.refreshSecs, 120)
        XCTAssertEqual(controller.payload.lang, "tr")
        XCTAssertNil(controller.payload.error)
        XCTAssertNil(controller.payload.updatedAt)
    }

    // MARK: - setRefreshSecs / setLang clamp + persist + notify

    @MainActor
    func testSetRefreshSecsClampsPersistsAndNotifies() {
        let controller = StateController(defaults: defaults, appVersion: "0.1.0")
        var notified: AppPayload?
        controller.onPayloadChange = { notified = $0 }

        controller.setRefreshSecs(150) // nearest allowed of [60,120,300,600] is 120

        XCTAssertEqual(controller.payload.refreshSecs, 120)
        XCTAssertEqual(notified?.refreshSecs, 120)
        XCTAssertEqual(SettingsStore.load(defaults: defaults).refreshSecs, 120)
    }

    @MainActor
    func testSetLangClampsPersistsAndNotifies() {
        let controller = StateController(defaults: defaults, appVersion: "0.1.0")
        var notified: AppPayload?
        controller.onPayloadChange = { notified = $0 }

        controller.setLang("de") // not in allowedLangs -> "auto"

        XCTAssertEqual(controller.payload.lang, "auto")
        XCTAssertEqual(notified?.lang, "auto")
        XCTAssertEqual(SettingsStore.load(defaults: defaults).lang, "auto")
    }
}
