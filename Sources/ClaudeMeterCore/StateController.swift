import Foundation
import Observation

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

/// The menu bar item's and panel's single source of truth.
public struct AppPayload: Equatable {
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

/// Keeps `AppPayload` current and tells the menu bar item when it changes.
///
/// Three independent sources feed it, each published as soon as it is ready
/// so that a slow one never holds up the others:
/// - limits: the snapshot Claude Code's status line writes
///   (`StatuslineBridge`), polled every few seconds;
/// - today's tokens and cost: the local transcript scan, on the refresh interval;
/// - the daily release check, the app's only network request.
///
/// `@MainActor` serializes all state changes; file reads and the transcript
/// scan run off the main actor.
@Observable
@MainActor
public final class StateController {
    public private(set) var payload: AppPayload

    /// Fired whenever the payload actually changed — the menu bar hook.
    public var onPayloadChange: ((AppPayload) -> Void)?

    /// Minimum spacing between two periodic refreshes (timer, wake, midnight)
    /// — collapses bursts into one.
    nonisolated static let minRefreshSpacingSecs: TimeInterval = 3
    /// The release check runs once per day...
    nonisolated static let updateCheckSpacingSecs: TimeInterval = 24 * 60 * 60
    /// ...but after a failure (typically: launched at login before the network
    /// was up) it is retried this soon.
    nonisolated static let updateRetrySpacingSecs: TimeInterval = 15 * 60
    /// How often the (tiny, local) status line snapshot is re-read, so the
    /// gauge follows Claude Code within seconds.
    nonisolated static let snapshotPollSecs = 10

    private let defaults: UserDefaults
    private let appVersion: String
    /// Injectable clock — real `Date.init` in production, fixed dates in tests.
    private let now: () -> Date
    private let scanner: TranscriptScanner
    private let latestReleaseTag: @Sendable () async -> String?

    private var lastAttempt: Date?
    private var nextUpdateCheck = Date.distantPast
    /// Why the last set-up attempt failed; shown until the next attempt.
    private var installFailure: String?
    private var timerTask: Task<Void, Never>?
    private var snapshotTask: Task<Void, Never>?
    /// This executable — what the status line command has to point at.
    private let binaryPath: String

    public convenience init(defaults: UserDefaults = .standard, appVersion: String) {
        self.init(defaults: defaults, appVersion: appVersion, now: Date.init)
    }

    /// Designated initializer with injectable clock and sources, for tests.
    init(
        defaults: UserDefaults,
        appVersion: String,
        now: @escaping () -> Date,
        scanner: TranscriptScanner = TranscriptScanner(),
        latestReleaseTag: @escaping @Sendable () async -> String? = UpdateCheck.latestReleaseTag
    ) {
        let settings = SettingsStore.load(defaults: defaults)
        self.defaults = defaults
        self.appVersion = appVersion
        self.now = now
        self.scanner = scanner
        self.latestReleaseTag = latestReleaseTag
        self.binaryPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
        self.payload = AppPayload(refreshSecs: settings.refreshSecs, lang: settings.lang)
    }

    /// Applies `change` to the payload and notifies, unless it was a no-op —
    /// so observers only redraw when there is something new to show.
    private func update(_ change: (inout AppPayload) -> Void) {
        var next = payload
        change(&next)
        guard next != payload else { return }
        payload = next
        onPayloadChange?(next)
    }

    /// Starts the two loops: the snapshot poll and the refresh interval.
    public func start() {
        // `self` is only held while working, not while sleeping, so the loops
        // end when the controller goes away.
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshLimits()
                try? await Task.sleep(for: .seconds(StateController.snapshotPollSecs), tolerance: .seconds(2))
                if self == nil { return }
            }
        }
        restartRefreshTimer(refreshNow: true)
    }

    private func restartRefreshTimer(refreshNow: Bool) {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            if refreshNow { await self?.refresh() }
            while let secs = self?.payload.refreshSecs {
                try? await Task.sleep(for: .seconds(secs), tolerance: .seconds(5))
                if Task.isCancelled { return }
                await self?.refresh()
            }
        }
    }

    // MARK: - Limits

    private func refreshLimits() async {
        let binaryPath = self.binaryPath
        let (installed, snapshot) = await Task.detached {
            (StatuslineInstaller.isInstalled(binaryPath: binaryPath), StatuslineBridge.load())
        }.value
        let limits = snapshot.map { StatuslineBridge.limits(from: $0, now: now()) }
        update {
            $0.statuslineInstalled = installed
            $0.session = limits?.session
            $0.weekly = limits?.weekly
            $0.updatedAt = snapshot.map { Date(timeIntervalSince1970: $0.capturedAt) }
            $0.error = StateController.statuslineError(
                installed: installed, hasSnapshot: snapshot != nil, installFailure: installFailure
            )
        }
    }

    /// The banner state: set-up needed (or just failed), or set up but Claude
    /// Code hasn't reported anything yet. Data already on disk is shown either way.
    nonisolated static func statuslineError(installed: Bool, hasSnapshot: Bool, installFailure: String? = nil) -> String? {
        if !installed { return installFailure ?? "statusline_setup" }
        return hasSnapshot ? nil : "statusline_waiting"
    }

    /// Points Claude Code's status line at this app (panel "Set up" button).
    public func installStatusline() async {
        let binaryPath = self.binaryPath
        let failure = await Task.detached { () -> String? in
            do {
                try StatuslineInstaller.install(binaryPath: binaryPath)
                return nil
            } catch StatuslineInstaller.InstallError.temporaryLocation {
                return "statusline_move_app"
            } catch {
                return "statusline_install_failed"
            }
        }.value
        installFailure = failure
        await refreshLimits()
    }

    public func uninstallStatusline() async {
        let binaryPath = self.binaryPath
        await Task.detached { try? StatuslineInstaller.uninstall(binaryPath: binaryPath) }.value
        await refreshLimits()
    }

    // MARK: - Refresh

    /// Re-reads everything local, right away: limits and today's stats. For
    /// when the user asks (button, opening the panel), so never throttled and
    /// never waiting for the network.
    public func refreshNow() async {
        async let limits: Void = refreshLimits()
        async let stats: Void = refreshToday()
        _ = await (limits, stats)
    }

    /// The periodic refresh: everything local and, when due, the release check.
    public func refresh() async {
        let attempt = now()
        if StateController.shouldThrottle(now: attempt, lastAttempt: lastAttempt) { return }
        lastAttempt = attempt

        async let local: Void = refreshNow()
        async let release: Void = checkForUpdate()
        _ = await (local, release)
    }

    private func refreshToday() async {
        let byModel = await scanner.scanToday(now: now(), calendar: .current)
        let email = await Task.detached { ClaudeAccount.email() }.value
        let (rows, total) = StateController.todayRows(from: byModel)
        update {
            $0.today = rows
            $0.totalCost = total
            $0.email = email
        }
    }

    /// Silent on failure: a notice already on screen stays, and the check is
    /// retried sooner than the next day.
    private func checkForUpdate() async {
        let started = now()
        guard started >= nextUpdateCheck else { return }
        nextUpdateCheck = started.addingTimeInterval(StateController.updateRetrySpacingSecs)
        guard let tag = await latestReleaseTag() else { return }
        nextUpdateCheck = started.addingTimeInterval(StateController.updateCheckSpacingSecs)
        update { $0.updateAvailable = UpdateCheck.isNewer(remote: tag, current: appVersion) ? tag : nil }
    }

    // MARK: - Settings

    public func setRefreshSecs(_ s: Int) {
        let clamped = SettingsStore.clampSecs(s)
        var settings = SettingsStore.load(defaults: defaults)
        settings.refreshSecs = clamped
        SettingsStore.save(settings, defaults: defaults)
        update { $0.refreshSecs = clamped }
        // Take effect now rather than after the current (longer) wait.
        if timerTask != nil { restartRefreshTimer(refreshNow: false) }
    }

    public func setLang(_ l: String) {
        let clamped = SettingsStore.clampLang(l)
        var settings = SettingsStore.load(defaults: defaults)
        settings.lang = clamped
        SettingsStore.save(settings, defaults: defaults)
        update { $0.lang = clamped }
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
        // A negative interval means the clock was set back; don't wait it out.
        return (0..<minRefreshSpacingSecs).contains(now.timeIntervalSince(lastAttempt))
    }
}
