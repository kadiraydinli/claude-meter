import AppKit
import ClaudeMeterCore

// `ClaudeMeter --statusline`: invoked by Claude Code as its status line
// command. Records the limits it was handed and exits — no app, no UI.
if CommandLine.arguments.contains("--statusline") {
    exit(StatuslineBridge.run(input: FileHandle.standardInput.readDataToEndOfFile()))
}

// `NSApplication.delegate` is a weak reference; this global keeps it alive.
let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
// Menu bar only: no Dock icon, no main menu, no windows.
app.setActivationPolicy(.accessory)
app.run()
