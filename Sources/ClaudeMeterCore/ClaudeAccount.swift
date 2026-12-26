import Foundation

/// The signed-in account's email address, read from Claude Code's config file
/// for the panel header. Nothing else is read: this app never touches Claude
/// Code's credentials.
public enum ClaudeAccount {
    /// Reads `oauthAccount.emailAddress` from the given `.claude.json` config file.
    /// Tolerant of any failure (missing file, bad JSON, missing keys) — returns nil.
    static func email(configURL: URL) -> String? {
        guard let data = try? Data(contentsOf: configURL),
              let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = config["oauthAccount"] as? [String: Any] else { return nil }
        return account["emailAddress"] as? String
    }

    /// Reads the account email from `~/.claude.json`.
    public static func email() -> String? {
        email(configURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json"))
    }
}
