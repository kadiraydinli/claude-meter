import Foundation
import Observation

/// Port of claude-meter-tauri/src-tauri/src/state.rs.
///
/// One model's token usage + cost for "today", ready for display.
public struct TodayRow: Equatable, Identifiable {
    public var id: String { model }
    public let model: String
    public let tokens: UInt64
    public let cost: Double

    public init(model: String, tokens: UInt64, cost: Double) {
        self.model = model
        self.tokens = tokens
        self.cost = cost
    }
}

/// The tray/panel's single source of truth (port of state.rs::AppPayload).
public struct AppPayload {
    public var session: LimitWindow?
    public var weekly: LimitWindow?
    public var today: [TodayRow]
    public var totalCost: Double
    public var email: String?
    public var updatedAt: Date?
    public var error: String?
    public var updateAvailable: String?
    public var refreshSecs: Int
    public var lang: String
    /// Whether Claude Code's status line is pointed at this app.
    public var statuslineInstalled: Bool

    public init(
        session: LimitWindow? = nil,
        weekly: LimitWindow? = nil,
        today: [TodayRow] = [],
        totalCost: Double = 0,
        email: String? = nil,
        updatedAt: Date? = nil,
        error: String? = nil,
        updateAvailable: String? = nil,
        refreshSecs: Int,
        lang: String,
        statuslineInstalled: Bool = false
    ) {
        self.session = session
        self.weekly = weekly
        self.today = today
        self.totalCost = totalCost
        self.email = email
        self.updatedAt = updatedAt
        self.error = error
        self.updateAvailable = updateAvailable
        self.refreshSecs = refreshSecs
        self.lang = lang
        self.statuslineInstalled = statuslineInstalled
    }
}

extension AppPayload {
    /// The limit the menu bar gauge tracks: the 5-hour session when the plan
    /// has one, otherwise the weekly all-models limit. `nil` until any limit
    /// is known.
    public var primaryWindow: LimitWindow? { session ?? weekly }

    public var hasLimitData: Bool { session != nil || weekly != nil }
}

/// Orchestrates refresh (status line limits + local transcript scan + update
/// check) and exposes the resulting `AppPayload` for the AppKit tray/panel to
/// render. Limits come only from the snapshot Claude Code's status line
/// writes (`StatuslineBridge`); the only network request is the daily
/// release check.
///
/// Pinned to `@MainActor`: `refresh()` is invoked from independent `Task {}`
/// blocks by the timer loop and the manual refresh button, alongside the
/// snapshot poll — without a shared actor, those bodies would run
/// concurrently on the global executor and the throttle's check-and-set (plus
/// the payload merge) would race. `@MainActor` serializes all of it for free.
/// Blocking work (file reads, transcript scan) still runs off the main actor
/// via `Task.detached`, so the main actor is never blocked.
@Observable
@MainActor
public final class StateController {
    public private(set) var payload: AppPayload

    /// Fired after every payload mutation batch — the AppKit tray hook.
    public var onPayloadChange: ((AppPayload) -> Void)?

    /// Minimum spacing between two refresh attempts, whatever triggered them
    /// (timer, manual button) — collapses bursts into one call.
    /// `nonisolated`: an immutable constant, safe to read from `shouldThrottle`'s
    /// nonisolated context (and from tests) without hopping to the main actor.
    nonisolated static let minRefreshSpacingSecs: TimeInterval = 3
    /// The release check runs at most once per this many seconds (one day).
    nonisolated static let updateCheckSpacingSecs: TimeInterval = 24 * 60 * 60

    private let defaults: UserDefaults
    private let appVersion: String
    /// Used by the release check only.
    private let session: URLSession
    /// Injectable clock — real `Date.init` in production, fixed dates in tests.
    private let now: () -> Date

    private var lastAttempt: Date?
    private var lastUpdateCheck: Date?
    private var timerTask: Task<Void, Never>?
    private var snapshotTask: Task<Void, Never>?
    /// This executable — what the status line command has to point at.
    private let binaryPath: String

    /// How often the (tiny, local) status line snapshot is re-read between
    /// full refreshes, so the gauge follows Claude Code within seconds.
    nonisolated static let snapshotPollSecs: UInt64 = 10

    public convenience init(defaults: UserDefaults = .standard, appVersion: String) {
        self.init(defaults: defaults, appVersion: appVersion, now: Date.init)
    }

    /// Designated initializer with an injectable clock, for throttle testing.
    init(defaults: UserDefaults, appVersion: String, now: @escaping () -> Date) {
        let settings = SettingsStore.load(defaults: defaults)
        self.defaults = defaults
        self.appVersion = appVersion
        self.now = now
        self.binaryPath = Bundle.main.executablePath ?? CommandLine.arguments[0]

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config)

        self.payload = AppPayload(refreshSecs: settings.refreshSecs, lang: settings.lang)
    }

    /// Kicks an initial refresh, then loops sleeping for `payload.refreshSecs`
    /// (re-read on each iteration, so a settings change takes effect on the
    /// next tick without restarting the loop).
    public func start() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            await self?.refresh()
            while !Task.isCancelled {
                // Re-checked (not captured strongly) each iteration, so the
                // loop lets `self` deallocate instead of being kept alive by
                // this task for as long as it keeps sleeping/looping.
                guard let secs = self?.payload.refreshSecs else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(secs, 1)) * 1_000_000_000)
                if Task.isCancelled { return }
                await self?.refresh()
            }
        }
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: StateController.snapshotPollSecs * 1_000_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                if await self.applyStatusline() { self.onPayloadChange?(self.payload) }
            }
        }
    }

    /// The only limit source: the snapshot Claude Code's status line last
    /// wrote (see `StatuslineBridge`). Local file reads only. Returns whether
    /// the payload changed.
    @discardableResult
    private func applyStatusline() async -> Bool {
        let binaryPath = self.binaryPath
        let (installed, snapshot) = await Task.detached {
            (StatuslineInstaller.isInstalled(binaryPath: binaryPath), StatuslineBridge.load())
        }.value

        var changed = payload.statuslineInstalled != installed
        payload.statuslineInstalled = installed

        let limits = snapshot.map { StatuslineBridge.limits(from: $0, now: now()) }
        let updatedAt = snapshot.map { Date(timeIntervalSince1970: $0.capturedAt) }
        let error = StateController.statuslineError(installed: installed, hasSnapshot: snapshot != nil)
        changed = changed || payload.session != limits?.session || payload.weekly != limits?.weekly
            || payload.updatedAt != updatedAt || payload.error != error
        payload.session = limits?.session
        payload.weekly = limits?.weekly
        payload.updatedAt = updatedAt
        payload.error = error
        return changed
    }

    /// The banner state: set-up needed, or set up but Claude Code hasn't
    /// reported anything yet. Data already on disk is shown either way.
    nonisolated static func statuslineError(installed: Bool, hasSnapshot: Bool) -> String? {
        if !installed { return "statusline_setup" }
        return hasSnapshot ? nil : "statusline_waiting"
    }

    /// Points Claude Code's status line at this app (panel "Set up" button).
    public func installStatusline() async {
        let binaryPath = self.binaryPath
        let ok = await Task.detached { (try? StatuslineInstaller.install(binaryPath: binaryPath)) != nil }.value
        await applyStatusline()
        if !ok { payload.error = "statusline_install_failed" }
        onPayloadChange?(payload)
    }

    public func uninstallStatusline() async {
        let binaryPath = self.binaryPath
        _ = await Task.detached { try? StatuslineInstaller.uninstall(binaryPath: binaryPath) }.value
        await applyStatusline()
        onPayloadChange?(payload)
    }

    /// Performs one refresh cycle: throttled, limits from the status line
    /// snapshot, always-recomputed local stats, gated update check.
    public func refresh() async {
        let attemptTime = now()
        if StateController.shouldThrottle(now: attemptTime, lastAttempt: lastAttempt) {
            return
        }
        lastAttempt = attemptTime

        // 1. limits: the status line snapshot (local file)
        await applyStatusline()

        // 2. local stats, off main thread
        let (rows, total) = await Task.detached { [now] () -> ([TodayRow], Double) in
            guard let root = TranscriptScanner.defaultProjectsDir() else { return ([], 0) }
            let byModel = TranscriptScanner.scanToday(root: root, now: now(), calendar: .current)
            return StateController.todayRows(from: byModel)
        }.value
        let email = await Task.detached { Credentials.accountEmail() }.value

        // 3. daily release check (silent on failure; gated to once per 24h)
        let checkTime = now()
        let updateCheckDue: Bool
        if let last = lastUpdateCheck, checkTime.timeIntervalSince(last) < StateController.updateCheckSpacingSecs {
            updateCheckDue = false
        } else {
            lastUpdateCheck = checkTime
            updateCheckDue = true
        }
        let latestTag = updateCheckDue ? await UpdateCheck.latestReleaseTag(session: session) : nil

        // 4. merge into payload (limit fields were set by applyStatusline)
        if updateCheckDue {
            payload.updateAvailable = latestTag.flatMap { tag in
                UpdateCheck.isNewer(remote: tag, current: appVersion) ? tag : nil
            }
        }
        payload.today = rows
        payload.totalCost = total
        payload.email = email

        onPayloadChange?(payload)
    }

    public func setRefreshSecs(_ s: Int) {
        let clamped = SettingsStore.clampSecs(s)
        var settings = SettingsStore.load(defaults: defaults)
        settings.refreshSecs = clamped
        SettingsStore.save(settings, defaults: defaults)
        payload.refreshSecs = clamped
        onPayloadChange?(payload)
    }

    public func setLang(_ l: String) {
        let clamped = SettingsStore.clampLang(l)
        var settings = SettingsStore.load(defaults: defaults)
        settings.lang = clamped
        SettingsStore.save(settings, defaults: defaults)
        payload.lang = clamped
        onPayloadChange?(payload)
    }

    // MARK: - Pure helpers (unit-tested directly)

    /// Builds display rows from per-model totals: drops zero-usage models
    /// (e.g. Claude Code's synthetic rows), sorts by cost descending, and
    /// returns the total cost across all models.
    ///
    /// `nonisolated` — pure function, no actor-isolated state involved.
    public nonisolated static func todayRows(from byModel: [String: ModelTotals]) -> ([TodayRow], Double) {
        let rows = byModel
            .filter { $0.value.usage.totalTokens > 0 }
            .map { model, totals in
                TodayRow(model: model, tokens: totals.usage.totalTokens, cost: totals.cost)
            }
            // Model name breaks cost ties so the row order is stable.
            .sorted { ($0.cost, $1.model) > ($1.cost, $0.model) }
        return (rows, rows.reduce(0) { $0 + $1.cost })
    }

    /// True when a refresh attempt at `now` must be suppressed because the
    /// last attempt (`lastAttempt`) was less than `minRefreshSpacingSecs` ago.
    /// A `nil` `lastAttempt` (no prior attempt) is never throttled.
    ///
    /// `nonisolated` — pure function, no actor-isolated state involved, so
    /// tests can call it directly without being on the main actor.
    nonisolated static func shouldThrottle(now: Date, lastAttempt: Date?) -> Bool {
        guard let lastAttempt else { return false }
        return now.timeIntervalSince(lastAttempt) < minRefreshSpacingSecs
    }
}
