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
    public var scoped: [ScopedLimit]
    public var today: [TodayRow]
    public var totalCost: Double
    public var email: String?
    public var updatedAt: Date?
    public var error: String?
    public var updateAvailable: String?
    public var refreshSecs: Int
    public var lang: String

    public init(
        session: LimitWindow? = nil,
        weekly: LimitWindow? = nil,
        scoped: [ScopedLimit] = [],
        today: [TodayRow] = [],
        totalCost: Double = 0,
        email: String? = nil,
        updatedAt: Date? = nil,
        error: String? = nil,
        updateAvailable: String? = nil,
        refreshSecs: Int,
        lang: String
    ) {
        self.session = session
        self.weekly = weekly
        self.scoped = scoped
        self.today = today
        self.totalCost = totalCost
        self.email = email
        self.updatedAt = updatedAt
        self.error = error
        self.updateAvailable = updateAvailable
        self.refreshSecs = refreshSecs
        self.lang = lang
    }
}

/// Orchestrates refresh (usage fetch + local transcript scan + update check)
/// and exposes the resulting `AppPayload` for the AppKit tray/panel to render.
///
/// Pinned to `@MainActor`: `refresh()` is invoked from independent `Task {}`
/// blocks by the timer loop, the manual refresh button, and popover-open —
/// without a shared actor, those bodies would run concurrently on the global
/// executor and the throttle's check-and-set (plus the token cache and
/// payload merge) would race. `@MainActor` serializes all of it for free.
/// Blocking work (Keychain/Process, transcript file scan) still runs off the
/// main actor via `Task.detached`, so the main actor is never blocked.
@Observable
@MainActor
public final class StateController {
    public private(set) var payload: AppPayload

    /// Fired after every payload mutation batch — the AppKit tray hook.
    public var onPayloadChange: ((AppPayload) -> Void)?

    /// Minimum spacing between two refresh attempts, whatever triggered them
    /// (timer, manual button, popover open) — collapses bursts into one call.
    /// `nonisolated`: an immutable constant, safe to read from `shouldThrottle`'s
    /// nonisolated context (and from tests) without hopping to the main actor.
    nonisolated static let minRefreshSpacingSecs: TimeInterval = 3
    /// The release check runs at most once per this many seconds (one day).
    nonisolated static let updateCheckSpacingSecs: TimeInterval = 24 * 60 * 60

    private let defaults: UserDefaults
    private let appVersion: String
    private let session: URLSession
    /// Injectable clock — real `Date.init` in production, fixed dates in tests.
    private let now: () -> Date

    /// OAuth access token, cached in memory only (never persisted/logged).
    private var token: String?
    private var lastAttempt: Date?
    private var lastUpdateCheck: Date?
    private var timerTask: Task<Void, Never>?

    public convenience init(defaults: UserDefaults = .standard, appVersion: String) {
        self.init(defaults: defaults, appVersion: appVersion, now: Date.init)
    }

    /// Designated initializer with an injectable clock, for throttle testing.
    init(defaults: UserDefaults, appVersion: String, now: @escaping () -> Date) {
        let settings = SettingsStore.load(defaults: defaults)
        self.defaults = defaults
        self.appVersion = appVersion
        self.now = now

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
    }

    /// Performs one refresh cycle: throttled, token-cached, 401-retry-once,
    /// stale-on-error merge, always-recomputed local stats, gated update check.
    public func refresh() async {
        let attemptTime = now()
        if StateController.shouldThrottle(now: attemptTime, lastAttempt: lastAttempt) {
            return
        }
        lastAttempt = attemptTime

        // 1. token (memory-first; keychain/file only when missing, off main thread)
        if token == nil {
            token = await Task.detached { Credentials.accessToken() }.value
        }

        var error: String?
        var usage: UsageSnapshot?

        if let t = token {
            switch await UsageAPI.fetch(token: t, session: session) {
            case .success(let u):
                usage = u
            case .failure(.unauthorized):
                // token may have rotated under us → re-read once, retry only if changed
                let fresh = await Task.detached { Credentials.accessToken() }.value
                token = fresh
                if let f = fresh, f != t {
                    switch await UsageAPI.fetch(token: f, session: session) {
                    case .success(let u): usage = u
                    case .failure: error = "unauthorized"
                    }
                } else {
                    error = "unauthorized"
                }
            case .failure(let e):
                error = StateController.mapError(e)
            }
        } else {
            error = "token_missing"
        }

        // 2. local stats always run (independent of network), off main thread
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

        // 4. merge into payload (stale-on-error: usage fields only overwritten on success)
        if let u = usage {
            payload.session = u.session
            payload.weekly = u.weekly
            payload.scoped = u.scoped
            payload.updatedAt = now()
        }
        if updateCheckDue {
            payload.updateAvailable = latestTag.flatMap { tag in
                UpdateCheck.isNewer(remote: tag, current: appVersion) ? tag : nil
            }
        }
        payload.today = rows
        payload.totalCost = total
        payload.email = email
        payload.error = error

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

    /// Maps a `FetchError` to the exact error string the panel expects.
    ///
    /// `nonisolated`: this is a pure function of its argument, with no access
    /// to actor-isolated state, so it can be called from any context
    /// (including synchronously from tests) without hopping to the main actor.
    public nonisolated static func mapError(_ e: FetchError) -> String {
        switch e {
        case .unauthorized:
            return "unauthorized"
        case .http(let code):
            return "http_\(code)"
        case .network:
            return "network"
        case .parse:
            return "parse"
        }
    }

    /// Builds display rows from a per-model token usage map: drops zero-usage
    /// models (e.g. Claude Code's synthetic rows), sorts by cost descending,
    /// and returns the total cost across all models (including any dropped
    /// zero-usage ones, which contribute 0 regardless).
    ///
    /// `nonisolated` — pure function, no actor-isolated state involved.
    public nonisolated static func todayRows(from byModel: [String: TokenUsage]) -> ([TodayRow], Double) {
        let rows = byModel
            .filter { $0.value.input + $0.value.output + $0.value.cacheWrite + $0.value.cacheRead > 0 }
            .map { model, usage -> TodayRow in
                let tokens = usage.input + usage.output + usage.cacheWrite + usage.cacheRead
                let cost = CostCalculator.costUSD(model: model, usage: usage) ?? 0
                return TodayRow(model: model, tokens: tokens, cost: cost)
            }
            .sorted { $0.cost > $1.cost }
        let total = CostCalculator.totalCost(byModel: byModel)
        return (rows, total)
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
