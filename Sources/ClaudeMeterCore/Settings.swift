import Foundation

/// Port of claude-meter-tauri/src-tauri/src/settings.rs, backed by UserDefaults
/// instead of a settings.json file.
public struct AppSettings: Equatable, Sendable {
    public var refreshSecs: Int
    public var lang: String

    public init(refreshSecs: Int, lang: String) {
        self.refreshSecs = refreshSecs
        self.lang = lang
    }
}

public enum SettingsStore {
    /// Refresh interval choices. The interval only drives the local transcript
    /// scan (today's tokens/cost) and the daily update check — limits come from
    /// the status line snapshot, which is polled separately. Floor 60s, default
    /// 5 minutes.
    public static let allowedSecs = [60, 120, 300, 600]

    public static let allowedLangs = ["auto", "tr", "en"]

    private static let refreshSecsKey = "refreshSecs"
    private static let langKey = "lang"

    private static let defaultSecs = 300
    private static let defaultLang = "auto"

    /// Snaps to the nearest allowed value; ties round down.
    public static func clampSecs(_ s: Int) -> Int {
        allowedSecs.min { a, b in
            let diffA = abs(a - s)
            let diffB = abs(b - s)
            if diffA != diffB { return diffA < diffB }
            return a < b // tie -> prefer the smaller (round down)
        }!
    }

    /// Validates a language code; anything unknown falls back to "auto".
    public static func clampLang(_ l: String) -> String {
        allowedLangs.contains(l) ? l : defaultLang
    }

    /// Loads settings from UserDefaults, snapping stored values via the clamps
    /// (e.g. values saved by older versions, like the removed 30s option).
    public static func load(defaults: UserDefaults) -> AppSettings {
        let storedSecs = defaults.object(forKey: refreshSecsKey) as? Int ?? defaultSecs
        let storedLang = defaults.string(forKey: langKey) ?? defaultLang
        return AppSettings(refreshSecs: clampSecs(storedSecs), lang: clampLang(storedLang))
    }

    public static func save(_ s: AppSettings, defaults: UserDefaults) {
        defaults.set(s.refreshSecs, forKey: refreshSecsKey)
        defaults.set(s.lang, forKey: langKey)
    }
}
