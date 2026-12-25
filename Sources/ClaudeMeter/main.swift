import AppKit
import ClaudeMeterCore

// `ClaudeMeter --statusline`: invoked by Claude Code as its status line
// command. Records the limits it was handed and exits — no app, no UI.
if CommandLine.arguments.contains("--statusline") {
    exit(StatuslineBridge.run(input: FileHandle.standardInput.readDataToEndOfFile()))
}

// Top-level code is not main-actor isolated in the Swift 5 language mode, but
// it does run on the main thread — assert that so the AppKit setup below can
// touch main-actor API directly. The delegate is held by this global because
// `NSApplication.delegate` is a weak reference.
let delegate = MainActor.assumeIsolated { AppDelegate() }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.delegate = delegate
    // Menu bar only: no Dock icon, no main menu, no windows.
    app.setActivationPolicy(.accessory)
    app.run()
}
