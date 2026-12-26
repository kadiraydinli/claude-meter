import XCTest
@testable import ClaudeMeterCore

// Every test works on a settings.json and a data directory inside a fresh
// temp directory — never the real ~/.claude or ~/Library.
final class StatuslineInstallerTests: XCTestCase {

    var root: URL!
    var settingsURL: URL!
    var dataDir: URL!

    let binary = "/Applications/ClaudeMeter.app/Contents/MacOS/ClaudeMeter"
    var ourCommand: String { "'\(binary)' --statusline" }

    let foreignJSON = #"{"type":"command","command":"~/.claude/statusline.sh","padding":2}"#
    var foreign: [String: Any] { ["type": "command", "command": "~/.claude/statusline.sh", "padding": 2] }

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claudemeter-installer-tests-\(UUID().uuidString)", isDirectory: true)
        settingsURL = root.appendingPathComponent("claude home/settings.json")
        dataDir = root.appendingPathComponent("data", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        root = nil
        settingsURL = nil
        dataDir = nil
        super.tearDown()
    }

    // MARK: - helpers

    private var wrappedURL: URL { dataDir.appendingPathComponent("wrapped-statusline.json") }
    private var backupURL: URL { dataDir.appendingPathComponent("settings.backup.json") }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func writeSettings(_ json: String, to url: URL? = nil) throws {
        let url = url ?? settingsURL!
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    private func readJSON(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func statusLine(_ url: URL? = nil) throws -> [String: Any] {
        try XCTUnwrap(readJSON(url ?? settingsURL)["statusLine"] as? [String: Any])
    }

    private func install(_ binaryPath: String? = nil) throws {
        try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: binaryPath ?? binary, dataDir: dataDir)
    }

    private func uninstall() throws {
        try StatuslineInstaller.uninstall(settingsURL: settingsURL, dataDir: dataDir)
    }

    private func isInstalled(_ binaryPath: String? = nil) -> Bool {
        StatuslineInstaller.isInstalled(settingsURL: settingsURL, binaryPath: binaryPath ?? binary)
    }

    /// Runs `command` through /bin/sh the way Claude Code would, with
    /// `printf '%s\n' "$0"` standing in for the binary, and returns argv[0].
    private func shellResolvedBinary(of command: String) throws -> String {
        let suffix = " --statusline"
        XCTAssertTrue(command.hasSuffix(suffix))
        let quoted = String(command.dropLast(suffix.count))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s' \(quoted)"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - commandLine / isOurs

    func testCommandLineSingleQuotesBinaryPath() throws {
        XCTAssertEqual(StatuslineInstaller.commandLine(binaryPath: binary), ourCommand)

        let withSpace = "/Users/some one/My Apps/ClaudeMeter.app/Contents/MacOS/ClaudeMeter"
        XCTAssertEqual(StatuslineInstaller.commandLine(binaryPath: withSpace), "'\(withSpace)' --statusline")
        XCTAssertEqual(try shellResolvedBinary(of: StatuslineInstaller.commandLine(binaryPath: withSpace)), withSpace)

        let withQuote = "/Users/o'brien/ClaudeMeter.app/Contents/MacOS/ClaudeMeter"
        XCTAssertEqual(StatuslineInstaller.commandLine(binaryPath: withQuote),
                       #"'/Users/o'\''brien/ClaudeMeter.app/Contents/MacOS/ClaudeMeter' --statusline"#)
        XCTAssertEqual(try shellResolvedBinary(of: StatuslineInstaller.commandLine(binaryPath: withQuote)), withQuote)

        let hostile = "/tmp/$HOME `id` \"x\" \\ ; ClaudeMeter"
        XCTAssertEqual(try shellResolvedBinary(of: StatuslineInstaller.commandLine(binaryPath: hostile)), hostile)
    }

    func testIsOurs() {
        XCTAssertTrue(StatuslineInstaller.isOurs(ourCommand))
        XCTAssertTrue(StatuslineInstaller.isOurs("'/some/old place/ClaudeMeter' --statusline"))
        XCTAssertFalse(StatuslineInstaller.isOurs(nil))
        XCTAssertFalse(StatuslineInstaller.isOurs(""))
        XCTAssertFalse(StatuslineInstaller.isOurs("~/.claude/statusline.sh"))
        XCTAssertFalse(StatuslineInstaller.isOurs("~/bin/other --statusline"))
        XCTAssertFalse(StatuslineInstaller.isOurs("echo ClaudeMeter"))
    }

    // MARK: - install into a missing / empty file

    func testInstallCreatesMissingSettingsFile() throws {
        XCTAssertFalse(exists(settingsURL))
        XCTAssertFalse(isInstalled())

        try install()

        let settings = try readJSON(settingsURL)
        XCTAssertEqual(Array(settings.keys), ["statusLine"])
        let line = try statusLine()
        XCTAssertEqual(line["type"] as? String, "command")
        XCTAssertEqual(line["command"] as? String, ourCommand)
        XCTAssertEqual(line.count, 2)

        XCTAssertTrue(isInstalled())
        XCTAssertFalse(isInstalled("/somewhere/else/ClaudeMeter"))
        XCTAssertFalse(exists(wrappedURL))
        XCTAssertFalse(exists(backupURL)) // there was nothing to back up
    }

    func testInstallQuotesBinaryPathsWithSpaceAndSingleQuote() throws {
        for path in ["/Users/some one/My Apps/ClaudeMeter.app/Contents/MacOS/ClaudeMeter",
                     "/Users/o'brien/ClaudeMeter.app/Contents/MacOS/ClaudeMeter"] {
            try install(path)
            let command = try XCTUnwrap(try statusLine()["command"] as? String)
            XCTAssertTrue(command.hasSuffix(" --statusline"), command)
            XCTAssertTrue(command.hasPrefix("'"), command)
            XCTAssertEqual(try shellResolvedBinary(of: command), path)
            XCTAssertTrue(isInstalled(path))
            XCTAssertFalse(isInstalled(binary))
        }
        XCTAssertFalse(exists(wrappedURL)) // re-pointing ours never wraps
    }

    func testInstallIntoEmptyOrWhitespaceOnlyFile() throws {
        for content in ["", " \n\t\r\n"] {
            try writeSettings(content)
            try install()
            XCTAssertEqual(try statusLine()["command"] as? String, ourCommand)
            XCTAssertTrue(isInstalled())
        }
    }

    // MARK: - install into an existing file

    func testInstallPreservesOtherKeysAndWritesBackup() throws {
        let original = """
        {
          "model": "opus",
          "permissions": {"allow": ["Bash(git status)", "Read(//tmp/**)"], "deny": []},
          "env": {"FOO": "bar/baz", "N": "1"},
          "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "rtk hook"}]}]},
          "includeCoAuthoredBy": false,
          "cleanupPeriodDays": 30
        }
        """
        try writeSettings(original)
        let before = try readJSON(settingsURL)

        try install()

        var after = try readJSON(settingsURL)
        XCTAssertEqual((after["statusLine"] as? [String: Any])?["command"] as? String, ourCommand)
        after.removeValue(forKey: "statusLine")
        XCTAssertEqual(after as NSDictionary, before as NSDictionary)

        XCTAssertEqual(try Data(contentsOf: backupURL), Data(original.utf8))
        XCTAssertFalse(exists(wrappedURL))
    }

    func testInstallDoesNotEscapeSlashesInSettings() throws {
        try writeSettings(#"{"env":{"PATH":"/usr/local/bin"}}"#)
        try install()
        let text = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertTrue(text.contains("/usr/local/bin"), text)
        XCTAssertFalse(text.contains("\\/"), text)
    }

    func testInstallOverForeignStatusLineWrapsIt() throws {
        try writeSettings(#"{"model":"opus","statusLine":\#(foreignJSON)}"#)

        try install()

        let line = try statusLine()
        XCTAssertEqual(line["type"] as? String, "command")
        XCTAssertEqual(line["command"] as? String, ourCommand)
        XCTAssertEqual(line["padding"] as? Int, 2)
        XCTAssertEqual(try readJSON(settingsURL)["model"] as? String, "opus")
        XCTAssertTrue(isInstalled())

        XCTAssertEqual(try readJSON(wrappedURL) as NSDictionary, foreign as NSDictionary)
        XCTAssertEqual(StatuslineBridge.wrappedCommand(dir: dataDir), "~/.claude/statusline.sh")
    }

    func testUninstallRestoresForeignStatusLineExactly() throws {
        let original = #"{"model":"opus","statusLine":\#(foreignJSON)}"#
        try writeSettings(original)
        let before = try readJSON(settingsURL)

        try install()
        try uninstall()

        XCTAssertEqual(try readJSON(settingsURL) as NSDictionary, before as NSDictionary)
        XCTAssertEqual(try statusLine() as NSDictionary, foreign as NSDictionary)
        XCTAssertFalse(exists(wrappedURL))
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dataDir))
        XCTAssertFalse(isInstalled())
    }

    // MARK: - reinstall

    func testReinstallSameBinaryDoesNotWrapOurOwnCommand() throws {
        try install()
        try install()
        XCTAssertFalse(exists(wrappedURL))
        XCTAssertEqual(try statusLine()["command"] as? String, ourCommand)
        XCTAssertTrue(isInstalled())
    }

    func testReinstallDifferentBinaryRepointsWithoutWrapping() throws {
        let moved = "/Users/someone/Downloads/ClaudeMeter.app/Contents/MacOS/ClaudeMeter"
        try install()
        try install(moved)
        XCTAssertFalse(exists(wrappedURL))
        XCTAssertEqual(try statusLine()["command"] as? String, "'\(moved)' --statusline")
        XCTAssertTrue(isInstalled(moved))
        XCTAssertFalse(isInstalled())
    }

    func testReinstallKeepsPreviouslyWrappedForeignCommand() throws {
        try writeSettings(#"{"statusLine":\#(foreignJSON)}"#)
        try install()
        let wrappedBefore = try Data(contentsOf: wrappedURL)

        try install()
        try install("/Users/someone/Downloads/ClaudeMeter.app/Contents/MacOS/ClaudeMeter")

        XCTAssertEqual(try Data(contentsOf: wrappedURL), wrappedBefore)
        XCTAssertEqual(StatuslineBridge.wrappedCommand(dir: dataDir), "~/.claude/statusline.sh")
        XCTAssertEqual(try statusLine()["padding"] as? Int, 2)

        try uninstall()
        XCTAssertEqual(try statusLine() as NSDictionary, foreign as NSDictionary)
    }

    // MARK: - uninstall

    func testUninstallWithoutWrappedFileRemovesStatusLineKey() throws {
        try writeSettings(#"{"model":"opus","env":{"A":"b"}}"#)
        let before = try readJSON(settingsURL)
        try install()

        try uninstall()

        let after = try readJSON(settingsURL)
        XCTAssertNil(after["statusLine"])
        XCTAssertEqual(after as NSDictionary, before as NSDictionary)
        XCTAssertFalse(isInstalled())
    }

    func testUninstallWorksForOurCommandAtAnyPath() throws {
        try install("/old/location/ClaudeMeter.app/Contents/MacOS/ClaudeMeter")
        try uninstall()
        XCTAssertNil(try readJSON(settingsURL)["statusLine"])
    }

    func testUninstallLeavesSomeoneElsesStatusLineUntouched() throws {
        let original = #"{ "statusLine" : \#(foreignJSON),   "model":"opus" }"#
        try writeSettings(original)

        try uninstall()

        XCTAssertEqual(try Data(contentsOf: settingsURL), Data(original.utf8))
        XCTAssertFalse(exists(backupURL))
        XCTAssertFalse(exists(wrappedURL))
    }

    func testUninstallWithoutStatusLineOrFileIsANoOp() throws {
        try uninstall() // no settings file at all
        XCTAssertFalse(exists(settingsURL))

        let original = #"{"model":"opus"}"#
        try writeSettings(original)
        try uninstall()
        XCTAssertEqual(try Data(contentsOf: settingsURL), Data(original.utf8))
    }

    // MARK: - unreadable settings

    func testInstallThrowsOnInvalidJSONAndLeavesFileUnchanged() throws {
        for original in ["{ \"model\": \"opus\", ", "[1, 2, 3]", "\"just a string\""] {
            try writeSettings(original)

            XCTAssertThrowsError(try install()) { error in
                XCTAssertEqual(error as? StatuslineInstaller.InstallError, .unreadableSettings)
            }

            XCTAssertEqual(try Data(contentsOf: settingsURL), Data(original.utf8))
            XCTAssertFalse(exists(wrappedURL))
            XCTAssertFalse(exists(backupURL))
            XCTAssertFalse(isInstalled())
        }
    }

    func testUninstallThrowsOnInvalidJSONAndLeavesFileUnchanged() throws {
        let original = "{ nope"
        try writeSettings(original)
        XCTAssertThrowsError(try uninstall()) { error in
            XCTAssertEqual(error as? StatuslineInstaller.InstallError, .unreadableSettings)
        }
        XCTAssertEqual(try Data(contentsOf: settingsURL), Data(original.utf8))
    }

    // MARK: - symlinked settings file

    func testSymlinkedSettingsFileStaysASymlink() throws {
        let real = root.appendingPathComponent("dotfiles/claude-settings.json")
        try writeSettings(#"{"model":"opus"}"#, to: real)
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: settingsURL, withDestinationURL: real)

        func assertStillSymlink(file: StaticString = #filePath, line: UInt = #line) throws {
            let type = try FileManager.default.attributesOfItem(atPath: settingsURL.path)[.type] as? FileAttributeType
            XCTAssertEqual(type, .typeSymbolicLink, file: file, line: line)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path), real.path,
                           file: file, line: line)
        }

        try install()
        try assertStillSymlink()
        // The real file was the one rewritten, and reading through the link agrees.
        XCTAssertEqual(try statusLine(real)["command"] as? String, ourCommand)
        XCTAssertEqual(try readJSON(real)["model"] as? String, "opus")
        XCTAssertEqual(try statusLine()["command"] as? String, ourCommand)
        XCTAssertTrue(isInstalled())

        try uninstall()
        try assertStillSymlink()
        XCTAssertNil(try readJSON(real)["statusLine"])
        XCTAssertEqual(try readJSON(real)["model"] as? String, "opus")
    }

    // MARK: - regressions

    private let appBinary = "/Applications/ClaudeMeter.app/Contents/MacOS/ClaudeMeter"

    func testInstallOverEmptyStatusLineClearsStaleWrappedFile() throws {
        // a foreign status line was wrapped earlier, then the user removed the entry by hand
        try writeSettings(#"{"statusLine":{"type":"command","command":"~/.claude/statusline.sh"}}"#)
        try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: appBinary, dataDir: dataDir)
        XCTAssertNotNil(StatuslineBridge.wrappedCommand(dir: dataDir))
        try writeSettings("{}")
        try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: appBinary, dataDir: dataDir)
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dataDir))
    }

    func testOddlyNamedBinaryIsRecognisedAsOursOnReinstall() throws {
        try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: "/tmp/build/meter", dataDir: dataDir)
        try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: "/tmp/build/meter", dataDir: dataDir)
        XCTAssertNil(StatuslineBridge.wrappedCommand(dir: dataDir))
    }

    func testUserScriptMentioningClaudeMeterIsNotOurs() {
        XCTAssertFalse(StatuslineInstaller.isOurs("~/ClaudeMeter-tools/my.sh --statusline"))
        XCTAssertTrue(StatuslineInstaller.isOurs("'/Users/x/Apps/ClaudeMeter.app/Contents/MacOS/ClaudeMeter' --statusline"))
    }

    func testUnreadableSettingsFileIsNeverReplaced() throws {
        try writeSettings(#"{"model":"opus"}"#)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: settingsURL.path)
        XCTAssertThrowsError(try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: appBinary, dataDir: dataDir)) {
            XCTAssertEqual($0 as? StatuslineInstaller.InstallError, .unreadableSettings)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), #"{"model":"opus"}"#)
    }

    func testInstallKeepsFilePermissions() throws {
        try writeSettings("{}")
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settingsURL.path)
        try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: appBinary, dataDir: dataDir)
        XCTAssertEqual(try fm.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? Int, 0o600)
    }

    func testRefusesToPointAtAReadOnlyVolume() throws {
        // The sealed system volume stands in for a mounted disk image.
        let path = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        XCTAssertThrowsError(try StatuslineInstaller.install(settingsURL: settingsURL, binaryPath: path, dataDir: dataDir)) {
            XCTAssertEqual($0 as? StatuslineInstaller.InstallError, .temporaryLocation)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path))
        XCTAssertFalse(StatuslineInstaller.isTemporaryLocation(NSTemporaryDirectory()))
    }
}
