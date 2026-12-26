import Foundation

/// Port of the `I18N` tables in claude-meter-tauri/ui/main.js.
///
/// Every user-visible string of the panel lives here, verbatim from the web
/// UI, so the native panel reads identically to the Tauri one.
public enum L10n {
    /// One language's string table. Parameterised entries are `@Sendable`
    /// closures so the tables stay literal transcriptions of the JS objects.
    public struct Table: Sendable {
        public let session: String
        public let weekly: String
        public let today: String
        public let noUsage: String
        public let refresh: String
        public let usedFmt: @Sendable (String) -> String
        public let updateFmt: @Sendable (String) -> String
        public let lang: String
        public let langAuto: String
        public let autostart: String
        public let autostartApproval: String
        public let autostartOpenSettings: String
        public let autostartMove: String
        public let autostartFailed: @Sendable (String) -> String
        public let refreshBtn: String
        public let refreshing: String
        public let refreshed: String
        public let quitBtn: String
        public let updated: @Sendable (String) -> String
        public let resetting: String
        public let resetsIn: @Sendable (String) -> String
        public let day: String
        public let hour: String
        public let min: String
        public let intervals: [Int: String]
        public let errors: Errors
        public let locale: String
        /// Tooltips for the header status dot (native-only addition — the
        /// Tauri panel colored this dot by the most-used limit instead).
        public let statusOk: String
        public let statusError: String
        public let statusSetup: String
        public let statusWaiting: String
        /// Status line connection (the limit source).
        public let setupBtn: String
        public let connection: String
        public let removeBtn: String

        public struct Errors: Sendable {
            public let statuslineSetup: String
            public let statuslineWaiting: String
            public let statuslineInstallFailed: String
            public let statuslineMoveApp: String
            public let generic: @Sendable (String) -> String
        }

        /// Localized label for a refresh interval; unknown values fall back to
        /// the raw number (same as `T.intervals[opt.value] ?? opt.value`).
        public func interval(_ secs: Int) -> String {
            intervals[secs] ?? String(secs)
        }

        /// Banner text for an error code: known keys first, then the catch-all.
        public func errorText(_ code: String) -> String {
            switch code {
            case "statusline_setup": return errors.statuslineSetup
            case "statusline_waiting": return errors.statuslineWaiting
            case "statusline_install_failed": return errors.statuslineInstallFailed
            case "statusline_move_app": return errors.statuslineMoveApp
            default: return errors.generic(code)
            }
        }

        /// Mirrors `fmtCountdown()` in main.js. `nil` date → empty string,
        /// already elapsed → "resetting…".
        public func countdown(to date: Date?, now: Date = Date()) -> String {
            guard let date else { return "" }
            let remaining = date.timeIntervalSince(now)
            if remaining <= 0 { return resetting }
            let totalMinutes = Int(remaining / 60)
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            let dur: String
            if h >= 24 {
                dur = "\(h / 24) \(day) \(h % 24) \(hour)"
            } else if h > 0 {
                dur = "\(h) \(hour) \(m) \(min)"
            } else {
                dur = "\(m) \(min)"
            }
            return resetsIn(dur)
        }

        /// Time-of-day string for the "Updated hh:mm" footer, in this table's
        /// locale (`toLocaleTimeString(locale, { hour, minute })`).
        public func timeOfDay(_ date: Date) -> String {
            let loc = Locale(identifier: locale)
            let formatter = DateFormatter()
            formatter.locale = loc
            // { hour: "2-digit", minute: "2-digit" }: a zero-padded hour in
            // the locale's own hour cycle — tr-TR "03:08", en-US "03:08 AM".
            // Only those two locales ever reach this, so picking between the
            // two patterns is exact (and `jjmm` does not pad).
            let usesAMPM = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: loc)?
                .contains("a") ?? false
            formatter.dateFormat = usesAMPM ? "hh:mm a" : "HH:mm"
            return formatter.string(from: date)
        }
    }

    public static let tr = Table(
        session: "Oturum · 5 saat",
        weekly: "Haftalık · tüm modeller",
        today: "Bugün",
        noUsage: "Bugün kullanım yok",
        refresh: "Yenileme",
        usedFmt: { p in "%\(p) kullanıldı" },
        updateFmt: { v in "Yeni sürüm \(v) yayında — indirmek için tıkla" },
        lang: "Dil",
        langAuto: "Otomatik",
        autostart: "Başlangıçta çalıştır",
        autostartApproval: "macOS izin bekliyor: Sistem Ayarları › Genel › Giriş Öğeleri'nde ClaudeMeter'ı açın.",
        autostartOpenSettings: "Giriş Öğeleri'ni aç",
        autostartMove: "Açılamadı. Uygulamayı Uygulamalar (Applications) klasörüne taşıyıp oradan açtıktan sonra tekrar deneyin.",
        autostartFailed: { e in "Açılamadı: \(e)" },
        refreshBtn: "Yenile",
        refreshing: "Yenileniyor…",
        refreshed: "✓ Güncel",
        quitBtn: "Çıkış",
        updated: { t in "Son limit verisi \(t)" },
        resetting: "sıfırlanıyor…",
        resetsIn: { t in "\(t) sonra sıfırlanır" },
        day: "gün",
        hour: "sa",
        min: "dk",
        intervals: [60: "1 dk", 120: "2 dk", 300: "5 dk", 600: "10 dk"],
        errors: Table.Errors(
            statuslineSetup: "Limitler Claude Code'un durum satırından okunur. Tek seferlik kurulum, Claude Code ayarlarına (~/.claude/settings.json) bir satır ekler.",
            statuslineWaiting: "Kurulum tamam. Limitler, Claude Code'da göndereceğiniz bir sonraki mesajdan sonra görünür.",
            statuslineInstallFailed: "Claude Code ayar dosyası (~/.claude/settings.json) güncellenemedi.",
            statuslineMoveApp: "Önce ClaudeMeter'ı Uygulamalar (Applications) klasörüne taşıyıp oradan açın, sonra tekrar deneyin.",
            generic: { e in "Hata: \(e)" }
        ),
        locale: "tr-TR",
        statusOk: "Bağlantı sağlıklı, veriler güncel",
        statusError: "Bir sorun var",
        statusSetup: "Kurulum gerekiyor",
        statusWaiting: "Claude Code'dan veri bekleniyor",
        setupBtn: "Kur",
        connection: "Claude Code bağlantısı",
        removeBtn: "Kaldır"
    )

    public static let en = Table(
        session: "Session · 5 hours",
        weekly: "Weekly · all models",
        today: "Today",
        noUsage: "No usage today",
        refresh: "Refresh",
        usedFmt: { p in "\(p)% used" },
        updateFmt: { v in "Version \(v) is available — click to download" },
        lang: "Language",
        langAuto: "Auto",
        autostart: "Launch at login",
        autostartApproval: "macOS is waiting for approval: turn on ClaudeMeter in System Settings › General › Login Items.",
        autostartOpenSettings: "Open Login Items",
        autostartMove: "Couldn't enable. Move the app to the Applications folder, open it from there, then try again.",
        autostartFailed: { e in "Couldn't enable: \(e)" },
        refreshBtn: "Refresh",
        refreshing: "Refreshing…",
        refreshed: "✓ Up to date",
        quitBtn: "Quit",
        updated: { t in "Last limit data \(t)" },
        resetting: "resetting…",
        resetsIn: { t in "resets in \(t)" },
        day: "d",
        hour: "h",
        min: "m",
        intervals: [60: "1 min", 120: "2 min", 300: "5 min", 600: "10 min"],
        errors: Table.Errors(
            statuslineSetup: "Limits are read from Claude Code's status line. A one-time setup adds one line to Claude Code's settings (~/.claude/settings.json).",
            statuslineWaiting: "Setup complete. Limits appear after the next message you send in Claude Code.",
            statuslineInstallFailed: "Couldn't update Claude Code's settings file (~/.claude/settings.json).",
            statuslineMoveApp: "Move ClaudeMeter to the Applications folder and open it from there first, then try again.",
            generic: { e in "Error: \(e)" }
        ),
        locale: "en-US",
        statusOk: "Connection healthy, data up to date",
        statusError: "Something went wrong",
        statusSetup: "Setup needed",
        statusWaiting: "Waiting for data from Claude Code",
        setupBtn: "Set up",
        connection: "Claude Code connection",
        removeBtn: "Remove"
    )

    /// `resolveLang()` from main.js: explicit "tr"/"en" win, anything else
    /// (i.e. "auto") follows the user's preferred language.
    public static func resolve(setting: String) -> Table {
        switch setting {
        case "tr": return tr
        case "en": return en
        default:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("tr") ? tr : en
        }
    }

    // MARK: - Number formatting (fmtTokens / cost, from main.js)

    /// "1.2M" / "12.3K" / "845" — same thresholds and precision as fmtTokens().
    public static func tokens(_ n: UInt64) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1e6) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1e3) }
        return String(n)
    }

    /// "$1.23" — `$${cost.toFixed(2)}`.
    public static func cost(_ c: Double) -> String {
        String(format: "$%.2f", c)
    }

    /// "~$12.34" — the today tile's total, which is an estimate.
    public static func totalCost(_ c: Double) -> String {
        String(format: "~$%.2f", c)
    }

    /// Rounded percent as shown next to a limit ("41" → "41% used").
    /// Rounds half away from zero, matching JS `toFixed(0)`.
    public static func percentText(_ utilization: Double) -> String {
        String(Int(utilization.rounded()))
    }
}
