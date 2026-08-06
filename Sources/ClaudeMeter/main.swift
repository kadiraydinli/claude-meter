import AppKit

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
