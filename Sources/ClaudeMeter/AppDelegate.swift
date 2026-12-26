import AppKit
import ClaudeMeterCore
import SwiftUI

/// Static app metadata read from the bundle (falls back for `swift run`,
/// where there is no Info.plist).
enum AppInfo {
    static let version: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"

    static let repoURL = URL(string: "https://github.com/kadiraydinli/claude-meter")!
}

/// Menu bar shell: owns the status item, the popover hosting `PanelView`, and
/// the `StateController` that feeds both.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var controller: StateController!

    /// When the popover last closed itself — see `togglePopover()`.
    private var lastClosedAt = Date.distantPast
    /// Global mouse monitor that dismisses the popover on outside clicks —
    /// `.transient` alone is unreliable for status-item popovers in an
    /// `.accessory` app (the outside click never reaches an inactive app).
    private var clickMonitor: Any?
    /// Slid under the popover's frame view so the chrome (arrow included)
    /// matches the panel background instead of the system popover material.
    private let popoverTint: NSView = {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor =
            NSColor(srgbRed: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255, alpha: 1).cgColor
        return view
    }()
    /// Port of `BLUR_HIDE_DEBOUNCE_MS` in claude-meter-tauri/src-tauri/src/lib.rs.
    private static let closeDebounce: TimeInterval = 0.3

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = StateController(appVersion: AppInfo.version)
        self.controller = controller

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageLeft
            button.target = self
            button.action = #selector(togglePopover)
        }

        let hosting = NSHostingController(rootView: PanelView(controller: controller))
        // Without this the popover keeps its own (smaller) content size and
        // clips the top of the SwiftUI panel instead of growing to fit it.
        hosting.sizingOptions = .preferredContentSize
        // The panel is a dark Control-Center-style surface in every system
        // appearance, so the popover chrome is pinned to dark too.
        hosting.view.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = hosting

        controller.onPayloadChange = { [weak self] payload in self?.apply(payload) }
        apply(controller.payload)
        controller.start()

        // Today's stats start over at midnight, not at the next interval tick.
        NotificationCenter.default.addObserver(
            self, selector: #selector(dayChanged), name: .NSCalendarDayChanged, object: nil
        )
    }

    @objc nonisolated private func dayChanged() {
        Task { @MainActor in await controller.refresh() }
    }

    /// The gauge and the title both track the session window's used fraction,
    /// or the weekly limit on plans without a session limit
    /// (`AppPayload.primaryWindow`).
    private func apply(_ payload: AppPayload) {
        guard let button = statusItem.button else { return }
        let used = payload.primaryWindow.map { max(0, min(100, $0.utilization)) / 100 }
        button.image = GaugeIcon.image(usedFraction: used)
        // Leading space keeps the title off the gauge (imagePosition .imageLeft).
        button.title = used.map { " \(Int(($0 * 100).rounded()))%" } ?? " –"
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // A `.transient` popover dismisses itself on the very mouse-down that
        // then fires this action, so `isShown` is already false and a click on
        // the status item would re-open what the user meant to close. Treat a
        // click landing right after a close as that same click (the Tauri
        // build debounces the identical race by 300 ms).
        if Date().timeIntervalSince(lastClosedAt) < Self.closeDebounce { return }

        // Opening the panel deliberately does NOT trigger a refresh: limits
        // already follow the status line snapshot poll, and today's stats
        // (a local transcript scan) come from the interval timer and the
        // manual refresh button.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Global monitors only see events delivered to OTHER apps, so clicks
        // inside the popover never land here — any hit means "outside".
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            // Hop to the main actor explicitly; AppKit does not document which
            // thread global-monitor handlers arrive on.
            DispatchQueue.main.async { self?.popover.performClose(nil) }
        }
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        // The popover's frame view (contentView's superview) draws the border
        // and arrow; a full-bleed subview below everything retints it. The
        // popover's own shape mask clips the layer to the arrowed outline.
        guard let contentView = popover.contentViewController?.view,
              let frameView = contentView.window?.contentView?.superview,
              popoverTint.superview !== frameView else { return }
        popoverTint.frame = frameView.bounds
        popoverTint.autoresizingMask = [.width, .height]
        frameView.addSubview(popoverTint, positioned: .below, relativeTo: nil)
    }

    func popoverDidClose(_ notification: Notification) {
        lastClosedAt = Date()
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }
}
