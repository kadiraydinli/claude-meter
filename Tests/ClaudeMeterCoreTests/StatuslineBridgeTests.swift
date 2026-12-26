import XCTest
@testable import ClaudeMeterCore

// Covers the documented data path: Claude Code hands `rate_limits` to the
// status line command on stdin, StatuslineBridge records it to a snapshot
// file. Every test works in its own temp directory — never the real
// ~/Library/Application Support/ClaudeMeter.
final class StatuslineBridgeTests: XCTestCase {

    typealias Window = StatuslineSnapshot.Window

    var dir: URL!
    /// A fixed "now" well before the documented example's reset times.
    let t: Double = 1_738_400_000
    var now: Date { Date(timeIntervalSince1970: t) }

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claudemeter-bridge-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        dir = nil
        super.tearDown()
    }

    private var snapshotURL: URL { dir.appendingPathComponent("usage.json") }

    private func data(_ s: String) -> Data { Data(s.utf8) }

    /// The documented shape, embedded in a larger status line input object.
    private let fullInput = """
    {
      "session_id": "abc123",
      "cwd": "/Users/someone/project",
      "model": {"id": "claude-opus-5", "display_name": "Opus"},
      "workspace": {"current_dir": "/Users/someone/project"},
      "rate_limits": {
        "five_hour": {"used_percentage": 23.5, "resets_at": 1738425600},
        "seven_day": {"used_percentage": 41.2, "resets_at": 1738857600}
      },
      "cost": {"total_cost_usd": 0.42}
    }
    """

    private let weeklyOnlyInput = """
    {"model": {"id": "claude-opus-5"}, "rate_limits": {"seven_day": {"used_percentage": 82, "resets_at": 1738857600}}}
    """

    private let noLimitsInput = """
    {"session_id": "abc123", "model": {"id": "claude-opus-5"}}
    """

    // MARK: - parseRateLimits

    func testParseFullDocumentedShape() throws {
        let parsed = try XCTUnwrap(StatuslineBridge.parseRateLimits(data(fullInput)))
        XCTAssertEqual(parsed.fiveHour, Window(usedPercentage: 23.5, resetsAt: 1_738_425_600))
        XCTAssertEqual(parsed.sevenDay, Window(usedPercentage: 41.2, resetsAt: 1_738_857_600))
    }

    func testParseWithoutRateLimitsKeyIsNil() {
        XCTAssertNil(StatuslineBridge.parseRateLimits(data(noLimitsInput)))
    }

    func testParseWeeklyOnlyPlanHasNoFiveHourWindow() throws {
        let parsed = try XCTUnwrap(StatuslineBridge.parseRateLimits(data(weeklyOnlyInput)))
        XCTAssertNil(parsed.fiveHour)
        XCTAssertEqual(parsed.sevenDay, Window(usedPercentage: 82, resetsAt: 1_738_857_600))
    }

    func testParseEmptyRateLimitsObjectIsNotNilButHasNoWindows() throws {
        let parsed = try XCTUnwrap(StatuslineBridge.parseRateLimits(data(#"{"rate_limits":{}}"#)))
        XCTAssertNil(parsed.fiveHour)
        XCTAssertNil(parsed.sevenDay)
    }

    func testParseWindowWithoutResetsAtKeepsPercentage() throws {
        let parsed = try XCTUnwrap(StatuslineBridge.parseRateLimits(
            data(#"{"rate_limits":{"five_hour":{"used_percentage":7}}}"#)))
        XCTAssertEqual(parsed.fiveHour, Window(usedPercentage: 7, resetsAt: nil))
    }

    func testParseWindowWithoutUsedPercentageIsDropped() throws {
        let parsed = try XCTUnwrap(StatuslineBridge.parseRateLimits(
            data(#"{"rate_limits":{"five_hour":{"resets_at":1738425600},"seven_day":{"used_percentage":"12"}}}"#)))
        XCTAssertNil(parsed.fiveHour)
        XCTAssertNil(parsed.sevenDay) // a string is not a number
    }

    func testParseGarbageIsNil() {
        XCTAssertNil(StatuslineBridge.parseRateLimits(data("not json at all")))
        XCTAssertNil(StatuslineBridge.parseRateLimits(Data()))
        XCTAssertNil(StatuslineBridge.parseRateLimits(Data([0xFF, 0x00, 0xFE])))
        XCTAssertNil(StatuslineBridge.parseRateLimits(data("[1, 2, 3]")))
        XCTAssertNil(StatuslineBridge.parseRateLimits(data(#"{"rate_limits": "nope"}"#)))
        XCTAssertNil(StatuslineBridge.parseRateLimits(data(#"{"rate_limits": null}"#)))
    }

    // MARK: - record

    func testRecordWritesSnapshotAndReturnsRoundedText() throws {
        let line = StatuslineBridge.record(input: data(fullInput), dir: dir, now: now)
        XCTAssertEqual(line, "5h 24% · 7d 41%") // 23.5 rounds up, 41.2 rounds down

        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotURL.path))
        let snapshot = try XCTUnwrap(StatuslineBridge.load(dir: dir))
        XCTAssertEqual(snapshot, StatuslineSnapshot(
            fiveHour: Window(usedPercentage: 23.5, resetsAt: 1_738_425_600),
            sevenDay: Window(usedPercentage: 41.2, resetsAt: 1_738_857_600),
            capturedAt: t
        ))
    }

    func testRecordRounding() {
        func line(_ five: String, _ seven: String) -> String? {
            StatuslineBridge.record(
                input: data(#"{"rate_limits":{"five_hour":{"used_percentage":\#(five)},"seven_day":{"used_percentage":\#(seven)}}}"#),
                dir: dir, now: now)
        }
        XCTAssertEqual(line("0", "100"), "5h 0% · 7d 100%")
        XCTAssertEqual(line("0.4", "99.5"), "5h 0% · 7d 100%")
        XCTAssertEqual(line("0.5", "99.49"), "5h 1% · 7d 99%")
    }

    func testRecordWeeklyOnlyReturnsOnlySevenDay() throws {
        let line = StatuslineBridge.record(input: data(weeklyOnlyInput), dir: dir, now: now)
        XCTAssertEqual(line, "7d 82%")

        let snapshot = try XCTUnwrap(StatuslineBridge.load(dir: dir))
        XCTAssertNil(snapshot.fiveHour)
        XCTAssertEqual(snapshot.sevenDay, Window(usedPercentage: 82, resetsAt: 1_738_857_600))
    }

    func testRecordCreatesMissingDataDirectory() {
        let nested = dir.appendingPathComponent("does/not/exist", isDirectory: true)
        XCTAssertEqual(StatuslineBridge.record(input: data(weeklyOnlyInput), dir: nested, now: now), "7d 82%")
        XCTAssertNotNil(StatuslineBridge.load(dir: nested))
    }

    func testRecordWithoutRateLimitsReturnsNilAndWritesNothing() {
        XCTAssertNil(StatuslineBridge.record(input: data(noLimitsInput), dir: dir, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
        XCTAssertNil(StatuslineBridge.load(dir: dir))
    }

    func testRecordWithoutRateLimitsLeavesExistingSnapshotUntouched() throws {
        StatuslineBridge.record(input: data(fullInput), dir: dir, now: now)
        let before = try Data(contentsOf: snapshotURL)

        let later = now.addingTimeInterval(3600)
        XCTAssertNil(StatuslineBridge.record(input: data(noLimitsInput), dir: dir, now: later))
        XCTAssertNil(StatuslineBridge.record(input: data("garbage"), dir: dir, now: later))

        XCTAssertEqual(try Data(contentsOf: snapshotURL), before)
    }

    func testRecordMergesWithStoredSnapshot() throws {
        // First run: both windows. The 5h window then resets and Claude Code
        // stops reporting it; the expired window must survive in the file.
        StatuslineBridge.record(input: data(fullInput), dir: dir, now: now)
        let afterReset = Date(timeIntervalSince1970: 1_738_425_600 + 120)
        let line = StatuslineBridge.record(input: data(weeklyOnlyInput), dir: dir, now: afterReset)
        XCTAssertEqual(line, "7d 82%") // the text only reflects what this run reported

        let snapshot = try XCTUnwrap(StatuslineBridge.load(dir: dir))
        XCTAssertEqual(snapshot.fiveHour, Window(usedPercentage: 23.5, resetsAt: 1_738_425_600))
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 82)
        XCTAssertEqual(snapshot.capturedAt, afterReset.timeIntervalSince1970)
    }

    func testLoadReturnsNilForMissingOrCorruptFile() throws {
        XCTAssertNil(StatuslineBridge.load(dir: dir))
        try data("{ not json").write(to: snapshotURL)
        XCTAssertNil(StatuslineBridge.load(dir: dir))
    }

    // MARK: - merge

    private func snapshot(five: Window? = nil, seven: Window? = nil, capturedAgo: Double) -> StatuslineSnapshot {
        StatuslineSnapshot(fiveHour: five, sevenDay: seven, capturedAt: t - capturedAgo)
    }

    func testMergeWithoutOldSnapshotTakesNewData() {
        let five = Window(usedPercentage: 10, resetsAt: t + 1000)
        let merged = StatuslineBridge.merge(old: nil, fiveHour: five, sevenDay: nil, now: now)
        XCTAssertEqual(merged, StatuslineSnapshot(fiveHour: five, sevenDay: nil, capturedAt: t))
    }

    func testMergeNewWindowReplacesOld() {
        let old = snapshot(five: Window(usedPercentage: 90, resetsAt: t + 100),
                           seven: Window(usedPercentage: 30, resetsAt: t + 5000), capturedAgo: 3600)
        let newFive = Window(usedPercentage: 2, resetsAt: t + 18_000)
        let newSeven = Window(usedPercentage: 31, resetsAt: t + 5000)
        let merged = StatuslineBridge.merge(old: old, fiveHour: newFive, sevenDay: newSeven, now: now)
        XCTAssertEqual(merged.fiveHour, newFive)
        XCTAssertEqual(merged.sevenDay, newSeven)
        XCTAssertEqual(merged.capturedAt, t)
    }

    func testMergeKeepsMissingWindowWhoseResetIsInThePast() {
        let expired = Window(usedPercentage: 77, resetsAt: t - 100)
        let old = snapshot(five: expired, capturedAgo: 200)
        let merged = StatuslineBridge.merge(old: old, fiveHour: nil, sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, expired)
        XCTAssertNil(merged.sevenDay)
    }

    func testMergeKeepsMissingWindowThatResetExactlyNow() {
        let expired = Window(usedPercentage: 77, resetsAt: t)
        let merged = StatuslineBridge.merge(old: snapshot(seven: expired, capturedAgo: 5),
                                            fiveHour: nil, sevenDay: nil, now: now)
        XCTAssertEqual(merged.sevenDay, expired)
    }

    func testMergeDropsMissingWindowThatIsStillRunningOutsideGuard() {
        let old = snapshot(five: Window(usedPercentage: 77, resetsAt: t + 100), capturedAgo: 3600)
        let merged = StatuslineBridge.merge(old: old, fiveHour: nil, sevenDay: nil, now: now)
        XCTAssertNil(merged.fiveHour)
        XCTAssertEqual(merged.capturedAt, t)
    }

    func testMergeWithinGuardKeepsRunningWindowAnotherSessionJustWrote() {
        let running = Window(usedPercentage: 77, resetsAt: t + 100)
        let old = snapshot(five: running, capturedAgo: 5)
        let merged = StatuslineBridge.merge(old: old, fiveHour: nil, sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, running)
        // stored data won, so this run doesn't count as an update
        XCTAssertEqual(merged.capturedAt, t - 5)
    }

    func testMergeDropsMissingWindowExpiredMoreThanSevenDaysAgo() {
        let week: Double = 7 * 24 * 60 * 60
        let justInside = Window(usedPercentage: 77, resetsAt: t - week + 1)
        let atLimit = Window(usedPercentage: 77, resetsAt: t - week)
        let longGone = Window(usedPercentage: 77, resetsAt: t - week - 3600)

        let kept = StatuslineBridge.merge(old: snapshot(five: justInside, capturedAgo: week),
                                          fiveHour: nil, sevenDay: nil, now: now)
        XCTAssertEqual(kept.fiveHour, justInside)

        for stale in [atLimit, longGone] {
            let merged = StatuslineBridge.merge(old: snapshot(five: stale, capturedAgo: week),
                                                fiveHour: nil, sevenDay: nil, now: now)
            XCTAssertNil(merged.fiveHour)
        }
    }

    func testMergeDropsMissingWindowWithoutResetTime() {
        let old = snapshot(five: Window(usedPercentage: 77, resetsAt: nil), capturedAgo: 3600)
        let merged = StatuslineBridge.merge(old: old, fiveHour: nil, sevenDay: nil, now: now)
        XCTAssertNil(merged.fiveHour)
    }

    func testMergeWithinGuardOlderResetDoesNotOverwriteNewer() {
        let stored = Window(usedPercentage: 5, resetsAt: t + 18_000)
        let old = snapshot(five: stored, capturedAgo: 60)
        // An idle session still showing the previous (already reset) window.
        let staleView = Window(usedPercentage: 95, resetsAt: t + 18_000 - 3600)
        let merged = StatuslineBridge.merge(old: old, fiveHour: staleView, sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, stored)
        // ignored input doesn't advance the timestamp, so the guard lapses
        // 10 minutes after the last real update
        XCTAssertEqual(merged.capturedAt, t - 60)
    }

    func testMergeWithinGuardEqualResetKeepsHigherPercentage() {
        let reset = t + 18_000
        let old = snapshot(five: Window(usedPercentage: 50, resetsAt: reset),
                           seven: Window(usedPercentage: 20, resetsAt: reset), capturedAgo: 60)
        let merged = StatuslineBridge.merge(
            old: old,
            fiveHour: Window(usedPercentage: 40, resetsAt: reset),  // lower: old percentage stays
            sevenDay: Window(usedPercentage: 25, resetsAt: reset),  // higher: new percentage wins
            now: now)
        XCTAssertEqual(merged.fiveHour, Window(usedPercentage: 50, resetsAt: reset))
        XCTAssertEqual(merged.sevenDay, Window(usedPercentage: 25, resetsAt: reset))
    }

    func testMergeWithinGuardTreatsResetsWithinAMinuteAsEqual() {
        let reset = t + 18_000
        let old = snapshot(five: Window(usedPercentage: 50, resetsAt: reset), capturedAgo: 60)
        let merged = StatuslineBridge.merge(old: old, fiveHour: Window(usedPercentage: 40, resetsAt: reset - 60),
                                            sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, Window(usedPercentage: 50, resetsAt: reset - 60))

        let older = StatuslineBridge.merge(old: old, fiveHour: Window(usedPercentage: 40, resetsAt: reset - 61),
                                           sevenDay: nil, now: now)
        XCTAssertEqual(older.fiveHour, Window(usedPercentage: 50, resetsAt: reset))
    }

    func testMergeWithinGuardNewerResetWins() {
        let old = snapshot(five: Window(usedPercentage: 95, resetsAt: t + 30), capturedAgo: 60)
        let fresh = Window(usedPercentage: 1, resetsAt: t + 18_000)
        let merged = StatuslineBridge.merge(old: old, fiveHour: fresh, sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, fresh)
    }

    func testMergeWithinGuardNewDataWithoutResetTimeWins() {
        let old = snapshot(five: Window(usedPercentage: 95, resetsAt: t + 30), capturedAgo: 60)
        let fresh = Window(usedPercentage: 1, resetsAt: nil)
        let merged = StatuslineBridge.merge(old: old, fiveHour: fresh, sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, fresh)
    }

    func testMergeOutsideGuardNewDataAlwaysWins() {
        let reset = t + 18_000
        for capturedAgo in [600.0, 601.0, 86_400.0] { // the guard is strictly "< 10 minutes"
            let old = snapshot(five: Window(usedPercentage: 50, resetsAt: reset),
                               seven: Window(usedPercentage: 50, resetsAt: reset), capturedAgo: capturedAgo)
            let olderReset = Window(usedPercentage: 95, resetsAt: reset - 3600)
            let lowerPercentage = Window(usedPercentage: 40, resetsAt: reset)
            let merged = StatuslineBridge.merge(old: old, fiveHour: olderReset, sevenDay: lowerPercentage, now: now)
            XCTAssertEqual(merged.fiveHour, olderReset, "capturedAgo \(capturedAgo)")
            XCTAssertEqual(merged.sevenDay, lowerPercentage, "capturedAgo \(capturedAgo)")
        }
    }

    func testMergeGuardStillAppliesJustInsideTenMinutes() {
        let reset = t + 18_000
        let stored = Window(usedPercentage: 50, resetsAt: reset)
        let merged = StatuslineBridge.merge(old: snapshot(five: stored, capturedAgo: 599),
                                            fiveHour: Window(usedPercentage: 95, resetsAt: reset - 3600),
                                            sevenDay: nil, now: now)
        XCTAssertEqual(merged.fiveHour, stored)
    }

    // MARK: - limits(from:now:)

    func testLimitsRunningWindowShowsUtilizationAndResetDate() {
        let snap = StatuslineSnapshot(fiveHour: Window(usedPercentage: 23.5, resetsAt: t + 3600),
                                      sevenDay: Window(usedPercentage: 41.2, resetsAt: t + 86_400), capturedAt: t)
        let limits = StatuslineBridge.limits(from: snap, now: now)
        XCTAssertEqual(limits.session, LimitWindow(utilization: 23.5, resetsAt: Date(timeIntervalSince1970: t + 3600)))
        XCTAssertEqual(limits.weekly, LimitWindow(utilization: 41.2, resetsAt: Date(timeIntervalSince1970: t + 86_400)))
    }

    func testLimitsWindowWhoseResetHasPassedReadsZeroWithoutCountdown() {
        let snap = StatuslineSnapshot(fiveHour: Window(usedPercentage: 99, resetsAt: t - 1),
                                      sevenDay: Window(usedPercentage: 60, resetsAt: t), capturedAt: t - 500)
        let limits = StatuslineBridge.limits(from: snap, now: now)
        XCTAssertEqual(limits.session, LimitWindow(utilization: 0, resetsAt: nil))
        XCTAssertEqual(limits.weekly, LimitWindow(utilization: 0, resetsAt: nil)) // reset == now counts as passed
    }

    func testLimitsAbsentWindowIsNil() {
        let weeklyOnly = StatuslineSnapshot(fiveHour: nil, sevenDay: Window(usedPercentage: 82, resetsAt: t + 10),
                                            capturedAt: t)
        let limits = StatuslineBridge.limits(from: weeklyOnly, now: now)
        XCTAssertNil(limits.session)
        XCTAssertEqual(limits.weekly?.utilization, 82)

        let empty = StatuslineBridge.limits(from: StatuslineSnapshot(fiveHour: nil, sevenDay: nil, capturedAt: t), now: now)
        XCTAssertNil(empty.session)
        XCTAssertNil(empty.weekly)
    }

    func testLimitsWindowWithoutResetTimeKeepsUtilization() {
        let snap = StatuslineSnapshot(fiveHour: Window(usedPercentage: 12, resetsAt: nil), sevenDay: nil, capturedAt: t)
        XCTAssertEqual(StatuslineBridge.limits(from: snap, now: now).session, LimitWindow(utilization: 12, resetsAt: nil))
    }

    // MARK: - wrappedCommand

    private func writeWrapped(_ json: String) throws {
        try data(json).write(to: dir.appendingPathComponent("wrapped-statusline.json"))
    }

    func testWrappedCommandIsNilWithoutFileOrCommand() throws {
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dir))
        try writeWrapped(#"{"type":"command"}"#)
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dir))
        try writeWrapped(#"{"type":"command","command":""}"#)
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dir))
        try writeWrapped("not json")
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dir))
    }

    func testWrappedCommandReadsCommand() throws {
        try writeWrapped(#"{"type":"command","command":"~/.claude/statusline.sh","padding":2}"#)
        XCTAssertEqual(StatuslineBridge.wrappedCommand(dir: dir), "~/.claude/statusline.sh")
    }

    // MARK: - run (chaining to the previous status line command)

    private func writeWrapped(command: String) throws {
        let obj: [String: Any] = ["type": "command", "command": command]
        try JSONSerialization.data(withJSONObject: obj)
            .write(to: dir.appendingPathComponent("wrapped-statusline.json"))
    }

    func testRunPassesExactStdinToWrappedCommandAndStillRecords() throws {
        // A directory with a space, to make sure the command goes through the shell intact.
        let outDir = dir.appendingPathComponent("captured output", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let captured = outDir.appendingPathComponent("stdin.bin")
        try writeWrapped(command: "cat > '\(captured.path)'")

        let input = data(fullInput + "\n\n  ") // trailing whitespace must arrive byte-for-byte
        let status = StatuslineBridge.run(input: input, dir: dir, now: now)

        XCTAssertEqual(status, 0)
        XCTAssertEqual(try Data(contentsOf: captured), input)

        let snapshot = try XCTUnwrap(StatuslineBridge.load(dir: dir))
        XCTAssertEqual(snapshot.fiveHour, Window(usedPercentage: 23.5, resetsAt: 1_738_425_600))
        XCTAssertEqual(snapshot.sevenDay, Window(usedPercentage: 41.2, resetsAt: 1_738_857_600))
        XCTAssertEqual(snapshot.capturedAt, t)
    }

    func testRunStillRunsWrappedCommandWhenInputHasNoRateLimits() throws {
        let captured = dir.appendingPathComponent("stdin.bin")
        try writeWrapped(command: "cat > '\(captured.path)'")

        let input = data(noLimitsInput)
        XCTAssertEqual(StatuslineBridge.run(input: input, dir: dir, now: now), 0)
        XCTAssertEqual(try Data(contentsOf: captured), input)
        XCTAssertNil(StatuslineBridge.load(dir: dir))
    }

    func testRunReturnsWrappedCommandExitCode() throws {
        try writeWrapped(command: "cat > /dev/null; exit 3")
        XCTAssertEqual(StatuslineBridge.run(input: data(fullInput), dir: dir, now: now), 3)
        XCTAssertNotNil(StatuslineBridge.load(dir: dir))
    }

    func testRunSurvivesWrappedCommandThatNeverReadsLargeStdin() throws {
        // Bigger than a pipe buffer: the write hits a closed pipe once the
        // command has exited, which must not kill or hang the process.
        try writeWrapped(command: "exit 0")
        let padding = String(repeating: "x", count: 512 * 1024)
        let input = data(#"{"padding":"\#(padding)","rate_limits":{"seven_day":{"used_percentage":82,"resets_at":1738857600}}}"#)
        XCTAssertEqual(StatuslineBridge.run(input: input, dir: dir, now: now), 0)
        XCTAssertEqual(StatuslineBridge.load(dir: dir)?.sevenDay?.usedPercentage, 82)
    }

    // MARK: - robustness

    func testConcurrentSessionsDoNotOverwriteNewerData() {
        // 40 sessions report the same window at once; the highest reading is
        // the newest one and must be what is left on disk, every time.
        let (now, reset) = (self.now, t + 9000)
        for round in 0..<10 {
            let dir = self.dir.appendingPathComponent("round\(round)", isDirectory: true)
            DispatchQueue.concurrentPerform(iterations: 40) { i in
                let input = #"{"rate_limits":{"five_hour":{"used_percentage":\#(i + 1),"resets_at":\#(reset)}}}"#
                StatuslineBridge.record(input: Data(input.utf8), dir: dir, now: now)
            }
            XCTAssertEqual(StatuslineBridge.load(dir: dir)?.fiveHour?.usedPercentage, 40, "round \(round)")
        }
    }

    func testOutOfRangePercentageIsClamped() {
        let input = #"{"rate_limits":{"five_hour":{"used_percentage":1e300,"resets_at":\#(t + 9000)},"seven_day":{"used_percentage":-3}}}"#
        XCTAssertEqual(StatuslineBridge.record(input: data(input), dir: dir, now: now), "5h 100% · 7d 0%")
    }

    func testCorruptSnapshotFileIsReplaced() throws {
        try data("{\"capturedAt\": 17").write(to: snapshotURL)
        XCTAssertNil(StatuslineBridge.load(dir: dir))
        StatuslineBridge.record(input: data(fullInput), dir: dir, now: now)
        XCTAssertEqual(StatuslineBridge.load(dir: dir)?.sevenDay?.usedPercentage, 41.2)
    }

    func testSnapshotFromTheFutureDoesNotBlockUpdates() {
        // The clock was set back: the stored timestamp lies a year ahead.
        let old = StatuslineSnapshot(
            fiveHour: Window(usedPercentage: 90, resetsAt: t + 9000), sevenDay: nil, capturedAt: t + 31_536_000
        )
        let merged = StatuslineBridge.merge(
            old: old, fiveHour: Window(usedPercentage: 5, resetsAt: t + 9000), sevenDay: nil, now: now
        )
        XCTAssertEqual(merged.fiveHour?.usedPercentage, 5)
        XCTAssertEqual(merged.capturedAt, t)
    }
}
