import Foundation

/// The limits Claude Code last handed to the status line command, as stored
/// on disk for the menu bar app.
///
/// This is the documented data source (https://code.claude.com/docs/en/statusline):
/// Claude Code passes a `rate_limits` object on stdin to the configured
/// `statusLine` command. ClaudeMeter registers itself as that command
/// (`ClaudeMeter --statusline`), records the limits here, and the app reads
/// the file — no credentials and no network involved.
public struct StatuslineSnapshot: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        /// 0...100
        public var usedPercentage: Double
        /// Unix epoch seconds
        public var resetsAt: Double?

        public init(usedPercentage: Double, resetsAt: Double?) {
            self.usedPercentage = usedPercentage
            self.resetsAt = resetsAt
        }
    }

    public var fiveHour: Window?
    public var sevenDay: Window?
    /// Unix epoch seconds of the status line run that produced this.
    public var capturedAt: Double

    public init(fiveHour: Window?, sevenDay: Window?, capturedAt: Double) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.capturedAt = capturedAt
    }
}

public enum StatuslineBridge {
    static let snapshotFile = "usage.json"
    static let wrappedFile = "wrapped-statusline.json"
    static let lockFile = "usage.lock"
    static let nestedEnvKey = "CLAUDEMETER_STATUSLINE"

    /// A window missing from new data is kept this long past its reset, so a
    /// row doesn't vanish just because Claude Code dropped the expired window.
    static let keepExpiredSecs: Double = 7 * 24 * 60 * 60
    /// Within this long of the last write, data that looks older than what is
    /// stored (another, idle session re-rendering) doesn't overwrite it.
    static let staleGuardSecs: Double = 10 * 60

    /// `~/Library/Application Support/ClaudeMeter` (`CLAUDEMETER_DATA_DIR`
    /// overrides it, for tests and manual checks).
    public static func dataDir() -> URL {
        if let override = ProcessInfo.processInfo.environment["CLAUDEMETER_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ClaudeMeter", isDirectory: true)
    }

    // MARK: - Parsing the status line input

    /// Extracts the limit windows from the status line stdin JSON. Returns nil
    /// when there is no `rate_limits` object at all (not a subscriber, or no
    /// API response in the session yet) — as opposed to an object that merely
    /// lacks a window, which is how a plan without a session limit looks.
    static func parseRateLimits(_ input: Data) -> (fiveHour: StatuslineSnapshot.Window?, sevenDay: StatuslineSnapshot.Window?)? {
        guard let obj = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let limits = obj["rate_limits"] as? [String: Any] else { return nil }
        func window(_ key: String) -> StatuslineSnapshot.Window? {
            guard let w = limits[key] as? [String: Any],
                  let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
            return .init(usedPercentage: min(max(used, 0), 100), resetsAt: (w["resets_at"] as? NSNumber)?.doubleValue)
        }
        return (window("five_hour"), window("seven_day"))
    }

    /// Folds freshly reported windows into the stored snapshot.
    static func merge(
        old: StatuslineSnapshot?,
        fiveHour: StatuslineSnapshot.Window?,
        sevenDay: StatuslineSnapshot.Window?,
        now: Date
    ) -> StatuslineSnapshot {
        let t = now.timeIntervalSince1970
        // (A timestamp in the future means the clock was set back: not recent.)
        let oldIsRecent = old.map { (0..<staleGuardSecs).contains(t - $0.capturedAt) } ?? false
        // Set when stored data was preferred over what this run reported.
        var keptOld = false

        func pick(_ new: StatuslineSnapshot.Window?, _ old: StatuslineSnapshot.Window?) -> StatuslineSnapshot.Window? {
            guard let new else {
                // Claude Code drops a window once it resets. Keep the expired
                // one (it renders as 0%) rather than hiding the row; a window
                // that is still running but no longer reported is gone.
                if let old, let reset = old.resetsAt, reset <= t, t - reset < keepExpiredSecs { return old }
                // Still running and written moments ago by another session:
                // this session just hasn't seen that window yet.
                if let old, oldIsRecent {
                    keptOld = true
                    return old
                }
                return nil
            }
            // Several sessions write here, each with the data of its own last
            // API response. Right after a write, don't let an idle session's
            // older view of the same window win.
            guard oldIsRecent, let old, let newReset = new.resetsAt, let oldReset = old.resetsAt else { return new }
            if newReset < oldReset - 60 {
                keptOld = true
                return old
            }
            if abs(newReset - oldReset) <= 60 {
                if new.usedPercentage < old.usedPercentage { keptOld = true }
                return .init(usedPercentage: max(new.usedPercentage, old.usedPercentage), resetsAt: newReset)
            }
            return new
        }

        let five = pick(fiveHour, old?.fiveHour)
        let seven = pick(sevenDay, old?.sevenDay)
        // A run whose data lost to the stored data doesn't count as an update:
        // the timestamp stays, so the guard lapses 10 minutes after the last
        // real update and "updated at" doesn't advance on stale input.
        return StatuslineSnapshot(
            fiveHour: five, sevenDay: seven,
            capturedAt: keptOld ? (old?.capturedAt ?? t) : t
        )
    }

    // MARK: - Snapshot file

    public static func load(dir: URL = dataDir()) -> StatuslineSnapshot? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(snapshotFile)) else { return nil }
        return try? JSONDecoder().decode(StatuslineSnapshot.self, from: data)
    }

    static func save(_ snapshot: StatuslineSnapshot, dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot).write(to: dir.appendingPathComponent(snapshotFile), options: .atomic)
    }

    /// What the panel shows for a snapshot at `now`: a window whose reset time
    /// has passed has started over, so it reads 0% with no countdown.
    public static func limits(from snapshot: StatuslineSnapshot, now: Date) -> (session: LimitWindow?, weekly: LimitWindow?) {
        func window(_ w: StatuslineSnapshot.Window?) -> LimitWindow? {
            guard let w else { return nil }
            if let reset = w.resetsAt, reset <= now.timeIntervalSince1970 {
                return LimitWindow(utilization: 0, resetsAt: nil)
            }
            return LimitWindow(utilization: w.usedPercentage, resetsAt: w.resetsAt.map(Date.init(timeIntervalSince1970:)))
        }
        return (window(snapshot.fiveHour), window(snapshot.sevenDay))
    }

    // MARK: - Running as the status line command

    /// Records the limits from one status line invocation and returns the
    /// text to show when ClaudeMeter is the only status line ("5h 12% · 7d 82%",
    /// nil when there is nothing to show). Input without `rate_limits` leaves
    /// the stored snapshot untouched.
    @discardableResult
    static func record(input: Data, dir: URL, now: Date) -> String? {
        guard let (fiveHour, sevenDay) = parseRateLimits(input) else { return nil }
        withLock(dir: dir) {
            let snapshot = merge(old: load(dir: dir), fiveHour: fiveHour, sevenDay: sevenDay, now: now)
            try? save(snapshot, dir: dir) // a status line must never fail loudly
        }
        let parts = [("5h", fiveHour), ("7d", sevenDay)].compactMap { label, w in
            w.map { "\(label) \(Int($0.usedPercentage.rounded()))%" }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Serializes load-merge-save between concurrent sessions, so that none
    /// overwrites the other's newer data. Waits briefly at most: showing the
    /// status line matters more than one update.
    private static func withLock(dir: URL, _ body: () -> Void) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.appendingPathComponent(lockFile).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return body() }
        defer { close(fd) } // also releases the lock
        for _ in 0..<100 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { break }
            usleep(2_000)
        }
        body()
    }

    /// The status line command that was configured before ClaudeMeter took
    /// over the slot, if any — it keeps rendering the status line.
    static func wrappedCommand(dir: URL) -> String? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(wrappedFile)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let command = obj["command"] as? String, !command.isEmpty else { return nil }
        return command
    }

    /// Entry point for `ClaudeMeter --statusline`: record, then render. Returns
    /// the process exit code.
    public static func run(input: Data, dir: URL = dataDir(), now: Date = Date()) -> Int32 {
        let line = record(input: input, dir: dir, now: now)
        // The marker stops a misconfigured chain (the wrapped command being
        // ClaudeMeter itself) from spawning itself forever.
        let nested = ProcessInfo.processInfo.environment[nestedEnvKey] != nil
        if !nested, let command = wrappedCommand(dir: dir) {
            return runWrapped(command, input: input)
        }
        if let line { print(line) }
        return 0
    }

    /// Runs the user's original status line command with the same stdin, its
    /// stdout/stderr going straight through.
    private static func runWrapped(_ command: String, input: Data) -> Int32 {
        signal(SIGPIPE, SIG_IGN) // the command may exit without reading stdin
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ProcessInfo.processInfo.environment.merging([nestedEnvKey: "1"]) { _, new in new }
        let stdin = Pipe()
        process.standardInput = stdin
        do {
            try process.run()
        } catch {
            return 0
        }
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
