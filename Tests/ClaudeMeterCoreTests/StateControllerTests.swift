import XCTest
@testable import ClaudeMeterCore

// Ported from claude-meter-tauri/src-tauri/src/state.rs (refresh orchestration),
// covering only the pure/synchronous parts here — async plumbing (status line
// snapshot poll, timer loop) is exercised manually.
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

    // MARK: - todayRows

    private func totals(_ model: String, input: UInt64, output: UInt64 = 0,
                        cacheWrite: UInt64 = 0, cacheRead: UInt64 = 0) -> ModelTotals {
        ModelTotals(model: model, usage: TokenUsage(input: input, output: output, cacheWrite: cacheWrite, cacheRead: cacheRead))
    }

    func testTodayRowsFiltersZeroUsageModels() {
        let (rows, _) = StateController.todayRows(from: [
            "claude-sonnet-4": totals("claude-sonnet-4", input: 100, output: 50),
            "<synthetic>": ModelTotals(),
        ])
        XCTAssertEqual(rows.map(\.model), ["claude-sonnet-4"])
    }

    func testTodayRowsSortsByCostDescending() {
        let (rows, _) = StateController.todayRows(from: [
            "claude-haiku-4-5": totals("claude-haiku-4-5", input: 1_000_000), // $1
            "claude-opus-5": totals("claude-opus-5", input: 1_000_000), // $5
            "claude-sonnet-4": totals("claude-sonnet-4", input: 1_000_000), // $3
        ])
        XCTAssertEqual(rows.map(\.model), ["claude-opus-5", "claude-sonnet-4", "claude-haiku-4-5"])
    }

    func testTodayRowsTotalIsSumOfModelCosts() {
        let (_, total) = StateController.todayRows(from: [
            "claude-sonnet-4": totals("claude-sonnet-4", input: 1_000_000), // $3
            "claude-opus-5": totals("claude-opus-5", input: 1_000_000), // $5
        ])
        XCTAssertEqual(total, 8.0, accuracy: 0.0001)
    }

    func testTodayRowsKeepsUnknownModelWithZeroCostButShowsTokens() {
        let (rows, total) = StateController.todayRows(from: [
            "some-unknown-model": totals("some-unknown-model", input: 100, output: 50),
        ])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.cost, 0)
        XCTAssertEqual(rows.first?.tokens, 150)
        XCTAssertEqual(total, 0)
    }

    func testTodayRowsTokensSumAllFourFields() {
        let (rows, _) = StateController.todayRows(from: [
            "claude-sonnet-4": totals("claude-sonnet-4", input: 10, output: 20, cacheWrite: 30, cacheRead: 40),
        ])
        XCTAssertEqual(rows.first?.tokens, 100)
    }

    // MARK: - primaryWindow (what the menu bar gauge tracks)

    func testPrimaryWindowPrefersSession() {
        let p = AppPayload(session: LimitWindow(utilization: 10, resetsAt: nil),
                           weekly: LimitWindow(utilization: 82, resetsAt: nil), refreshSecs: 60, lang: "en")
        XCTAssertEqual(p.primaryWindow?.utilization, 10)
    }

    func testPrimaryWindowFallsBackToWeeklyWithoutSession() {
        let p = AppPayload(weekly: LimitWindow(utilization: 82, resetsAt: nil), refreshSecs: 60, lang: "en")
        XCTAssertEqual(p.primaryWindow?.utilization, 82)
        XCTAssertTrue(p.hasLimitData)
    }

    func testPrimaryWindowIsNilWithoutData() {
        let p = AppPayload(refreshSecs: 60, lang: "en")
        XCTAssertNil(p.primaryWindow)
        XCTAssertFalse(p.hasLimitData)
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

    func testThrottleDoesNotWaitOutAClockSetBack() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(StateController.shouldThrottle(now: base.addingTimeInterval(-86_400), lastAttempt: base))
    }

    func testThrottleAllowsFirstCallWithNoPriorAttempt() {
        XCTAssertFalse(StateController.shouldThrottle(now: Date(), lastAttempt: nil))
    }

    // MARK: - statuslineError (the banner state)

    func testStatuslineErrorTruthTable() {
        XCTAssertEqual(StateController.statuslineError(installed: false, hasSnapshot: false), "statusline_setup")
        // Not set up wins even when an old snapshot is still on disk.
        XCTAssertEqual(StateController.statuslineError(installed: false, hasSnapshot: true), "statusline_setup")
        XCTAssertEqual(StateController.statuslineError(installed: true, hasSnapshot: false), "statusline_waiting")
        XCTAssertNil(StateController.statuslineError(installed: true, hasSnapshot: true))
        // A failed set-up stays visible until it is set up after all.
        XCTAssertEqual(StateController.statuslineError(installed: false, hasSnapshot: true, installFailure: "x"), "x")
        XCTAssertNil(StateController.statuslineError(installed: true, hasSnapshot: true, installFailure: "x"))
    }

    // MARK: - init loads settings into payload
    // StateController is @MainActor (serializes refresh's throttle/payload
    // state across the timer loop, manual button, and snapshot poll),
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
        SettingsStore.save(AppSettings(refreshSecs: 300, lang: "tr"), defaults: defaults)
        let controller = StateController(defaults: defaults, appVersion: "0.1.0")
        var notified: AppPayload?
        controller.onPayloadChange = { notified = $0 }

        controller.setLang("de") // not in allowedLangs -> "auto"

        XCTAssertEqual(controller.payload.lang, "auto")
        XCTAssertEqual(notified?.lang, "auto")
        XCTAssertEqual(SettingsStore.load(defaults: defaults).lang, "auto")
    }

    // MARK: - refresh

    /// Release check stand-in: hands out `tags` in order, then nil.
    private actor FakeReleases {
        private var tags: [String?]
        private(set) var calls = 0
        init(_ tags: [String?]) { self.tags = tags }
        func next() -> String? {
            calls += 1
            return tags.isEmpty ? nil : tags.removeFirst()
        }
    }

    @MainActor private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    @MainActor
    private func makeController(_ clock: Clock, releases: @escaping @Sendable () async -> String?) -> StateController {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return StateController(
            defaults: defaults, appVersion: "0.2.0", now: { MainActor.assumeIsolated { clock.now } },
            scanner: TranscriptScanner(root: nowhere), latestReleaseTag: releases
        )
    }

    @MainActor
    func testFailedUpdateCheckIsRetriedWithoutWaitingADay() async {
        let clock = Clock(), releases = FakeReleases([nil, "v0.3.0"])
        let controller = makeController(clock) { await releases.next() }
        await controller.refresh()
        XCTAssertNil(controller.payload.updateAvailable)
        clock.now += 20 * 60
        await controller.refresh()
        XCTAssertEqual(controller.payload.updateAvailable, "v0.3.0")
        // succeeded: not asked again until the next day
        clock.now += 20 * 60
        await controller.refresh()
        let calls = await releases.calls
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testUpdateNoticeSurvivesALaterFailedCheck() async {
        let clock = Clock(), releases = FakeReleases(["v0.3.0", nil])
        let controller = makeController(clock) { await releases.next() }
        await controller.refresh()
        clock.now += 25 * 60 * 60
        await controller.refresh()
        let calls = await releases.calls
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(controller.payload.updateAvailable, "v0.3.0")
    }

    @MainActor
    func testSlowUpdateCheckDoesNotHoldBackTheRest() async {
        let clock = Clock()
        let controller = makeController(clock) {
            try? await Task.sleep(for: .seconds(60)) // cancelled at the end of the test
            return nil
        }
        let published = expectation(description: "payload published while the check is still running")
        published.assertForOverFulfill = false
        controller.onPayloadChange = { _ in published.fulfill() }
        let refresh = Task { await controller.refresh() }
        await fulfillment(of: [published], timeout: 5)
        refresh.cancel()
        await refresh.value
    }

    @MainActor
    func testUnchangedPayloadIsNotPublishedAgain() async {
        let clock = Clock()
        let controller = makeController(clock) { nil }
        await controller.refresh()
        var published = 0
        controller.onPayloadChange = { _ in published += 1 }
        clock.now += 60
        await controller.refresh()
        XCTAssertEqual(published, 0)
    }

    @MainActor
    func testManualRefreshIsNeitherThrottledNorWaitingForTheNetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let releases = FakeReleases([]), now = Date()
        let controller = StateController(
            defaults: defaults, appVersion: "0.2.0", now: { now },
            scanner: TranscriptScanner(root: root), latestReleaseTag: { await releases.next() }
        )
        await controller.refresh()
        XCTAssertTrue(controller.payload.today.isEmpty)

        // New usage right after the periodic refresh (same instant): the
        // button must still pick it up.
        let time = now.formatted(.iso8601)
        try Data(#"{"type":"assistant","timestamp":"\#(time)","requestId":"r","message":{"id":"m","model":"claude-opus-5","usage":{"output_tokens":7}}}"#.utf8)
            .write(to: root.appendingPathComponent("a.jsonl"))
        await controller.refreshNow()
        XCTAssertEqual(controller.payload.today.first?.tokens, 7)
        let calls = await releases.calls
        XCTAssertEqual(calls, 1)
    }
}
