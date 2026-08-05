import Foundation

/// Port of claude-meter-tauri/src-tauri/src/credentials.rs.
///
/// SECURITY: the OAuth access token returned by `accessToken()` is memory-only.
/// It must never be written to disk, logged, printed, or included in an error message.
public enum Credentials {

    /// Parses `{"claudeAiOauth":{"accessToken":"...", ...}}` and returns the access token,
    /// or nil if the input isn't valid JSON or doesn't have the expected shape.
    public static func parseAccessToken(_ raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data),
              let obj = json as? [String: Any] else { return nil }
        guard let oauth = obj["claudeAiOauth"] as? [String: Any] else { return nil }
        return oauth["accessToken"] as? String
    }

    /// Reads the raw contents of `~/.claude/.credentials.json`, or nil if it can't be read.
    private static func credentialsFileContents() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = home.appendingPathComponent(".claude").appendingPathComponent(".credentials.json")
        return try? String(contentsOf: path, encoding: .utf8)
    }

    /// Runs `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w` and
    /// returns its trimmed stdout. Falls back to the on-disk credentials file if the command
    /// fails to launch, exits non-zero, or produces empty output.
    private static func readRaw() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = Pipe() // discard stderr; never surface it (may echo secrets)

        do {
            try process.run()
        } catch {
            return credentialsFileContents()
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            return credentialsFileContents()
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !output.isEmpty else {
            return credentialsFileContents()
        }
        return output
    }

    /// Resolves the OAuth access token via the macOS Keychain, falling back to the
    /// on-disk credentials file. NEVER log or persist the returned token.
    public static func accessToken() -> String? {
        guard let raw = readRaw() else { return nil }
        return parseAccessToken(raw)
    }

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
