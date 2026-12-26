import Foundation

/// Registers `ClaudeMeter --statusline` as Claude Code's status line command
/// in `~/.claude/settings.json`, and undoes it.
///
/// A status line the user already had is not lost: its settings object is
/// saved next to the snapshot, `StatuslineBridge` keeps running its command
/// for the visible output, and `uninstall` puts it back.
public enum StatuslineInstaller {
    public enum InstallError: Error, Equatable {
        /// settings.json exists but isn't a JSON object — left untouched.
        case unreadableSettings
        /// The app runs from a disk image or a Gatekeeper-translocated copy:
        /// a path that will be gone, so nothing must point at it.
        case temporaryLocation
    }

    static let flag = "--statusline"
    static let backupFile = "settings.backup.json"

    public static func defaultSettingsURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude").appendingPathComponent("settings.json")
    }

    /// `'/path/to/ClaudeMeter' --statusline` — single-quoted for the shell.
    static func commandLine(binaryPath: String) -> String {
        "'" + binaryPath.replacingOccurrences(of: "'", with: "'\\''") + "' " + flag
    }

    /// True for a status line command written by `install`: exactly the
    /// command for `binaryPath`, or the same shape pointing at a ClaudeMeter
    /// binary elsewhere (the app was moved). A user's own script that merely
    /// mentions ClaudeMeter doesn't match.
    static func isOurs(_ command: String?, binaryPath: String? = nil) -> Bool {
        guard let command else { return false }
        if let binaryPath, command == commandLine(binaryPath: binaryPath) { return true }
        return command.hasPrefix("'") && command.hasSuffix("/ClaudeMeter' " + flag)
    }

    private static func readSettings(_ url: URL) throws -> [String: Any] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return [:] // no file yet
        } catch {
            // It exists but can't be read. Treating that as "no file" would
            // replace the user's settings with just our entry.
            throw InstallError.unreadableSettings
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw InstallError.unreadableSettings
        }
        return obj
    }

    private static func writeSettings(_ settings: [String: Any], to url: URL, dataDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        if let current = try? Data(contentsOf: url) {
            try current.write(to: dataDir.appendingPathComponent(backupFile), options: .atomic)
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(
            withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try data.write(to: url, options: .atomic)
    }

    /// Disk images and translocated apps are both mounted read-only.
    static func isTemporaryLocation(_ path: String) -> Bool {
        var volume = statfs()
        return statfs(path, &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) != 0
    }

    /// True when settings.json points the status line at exactly this binary.
    public static func isInstalled(settingsURL: URL = defaultSettingsURL(), binaryPath: String) -> Bool {
        let settings = (try? readSettings(settingsURL.resolvingSymlinksInPath())) ?? [:]
        let command = (settings["statusLine"] as? [String: Any])?["command"] as? String
        return command == commandLine(binaryPath: binaryPath)
    }

    public static func install(
        settingsURL: URL = defaultSettingsURL(),
        binaryPath: String,
        dataDir: URL = StatuslineBridge.dataDir()
    ) throws {
        if isTemporaryLocation(binaryPath) { throw InstallError.temporaryLocation }
        let url = settingsURL.resolvingSymlinksInPath() // keep a symlinked dotfile a symlink
        var settings = try readSettings(url)
        var statusLine = settings["statusLine"] as? [String: Any] ?? [:]

        // Someone else's status line: remember it so it keeps rendering.
        // (Ours pointing at an old path is simply re-pointed.)
        let wrappedURL = dataDir.appendingPathComponent(StatuslineBridge.wrappedFile)
        let existing = statusLine["command"] as? String ?? ""
        if existing.isEmpty {
            // No status line any more: a previously saved one is out of date.
            try? FileManager.default.removeItem(at: wrappedURL)
        } else if !isOurs(existing, binaryPath: binaryPath) {
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            let wrapped = try JSONSerialization.data(withJSONObject: statusLine, options: [.prettyPrinted, .sortedKeys])
            try wrapped.write(to: wrappedURL, options: .atomic)
        }

        statusLine["type"] = "command"
        statusLine["command"] = commandLine(binaryPath: binaryPath)
        settings["statusLine"] = statusLine
        try writeSettings(settings, to: url, dataDir: dataDir)
    }

    /// Restores the previous status line (or removes the entry). A status line
    /// that isn't ClaudeMeter's is left alone.
    public static func uninstall(
        settingsURL: URL = defaultSettingsURL(),
        binaryPath: String? = nil,
        dataDir: URL = StatuslineBridge.dataDir()
    ) throws {
        let url = settingsURL.resolvingSymlinksInPath()
        var settings = try readSettings(url)
        let command = (settings["statusLine"] as? [String: Any])?["command"] as? String
        guard isOurs(command, binaryPath: binaryPath) else { return }

        let wrappedURL = dataDir.appendingPathComponent(StatuslineBridge.wrappedFile)
        if let data = try? Data(contentsOf: wrappedURL),
           let wrapped = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            settings["statusLine"] = wrapped
        } else {
            settings.removeValue(forKey: "statusLine")
        }
        try writeSettings(settings, to: url, dataDir: dataDir)
        try? FileManager.default.removeItem(at: wrappedURL)
    }
}
