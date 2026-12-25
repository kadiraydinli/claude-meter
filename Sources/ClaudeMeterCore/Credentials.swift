import Foundation

/// Reads the signed-in account's email address from Claude Code's config file,
/// for display in the panel header. Nothing else is read: this app never
/// touches Claude Code's credentials.
public enum Credentials {

    /// Reads `oauthAccount.emailAddress` from the given `.claude.json` config file.
    /// Tolerant of any failure (missing file, bad JSON, missing keys) — returns nil.
    public static func accountEmail(configURL: URL) -> String? {
        guard let raw = try? String(contentsOf: configURL, encoding: .utf8),
              let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data),
              let obj = json as? [String: Any] else { return nil }
        guard let oauthAccount = obj["oauthAccount"] as? [String: Any] else { return nil }
        return oauthAccount["emailAddress"] as? String
    }

    /// Reads the account email from `~/.claude.json`.
    public static func accountEmail() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return accountEmail(configURL: home.appendingPathComponent(".claude.json"))
    }
}
