import AppKit
import ClaudeMeterCore
import ServiceManagement
import SwiftUI

/// Panel colors — a direct transcription of the `:root` custom properties in
/// claude-meter-tauri/ui/style.css (macOS Control Center language).
private enum Palette {
    static let bg = Color(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255)
    static let tile = Color.white.opacity(0x0D / 255)
    static let hairline = Color.white.opacity(0x14 / 255)
    static let text = Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255)
    static let text2 = Color(red: 0x98 / 255, green: 0x98 / 255, blue: 0x9D / 255)
    static let text3 = Color(red: 0x6E / 255, green: 0x6E / 255, blue: 0x73 / 255)
    static let red = Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255)
    static let green = Color(red: 50 / 255, green: 215 / 255, blue: 75 / 255)
    static let softRed = Color(red: 0xFF / 255, green: 0x69 / 255, blue: 0x61 / 255)
    static let yellow = Color(red: 0xFF / 255, green: 0xD6 / 255, blue: 0x0A / 255)
    static let blue = Color(red: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255)
    static let softBlue = Color(red: 0x7A / 255, green: 0xB8 / 255, blue: 0xFF / 255)
    static let track = Color.white.opacity(0x1A / 255)
    static let control = Color.white.opacity(0x14 / 255)
}

/// The popover's contents — a native rebuild of claude-meter-tauri/ui.
struct PanelView: View {
    let controller: StateController

    /// Seconds left on the manual-refresh cooldown (0 = ready).
    @State private var cooldown = 0
    @State private var cooldownTask: Task<Void, Never>?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    /// Why the last launch-at-login change didn't take, shown under the toggle.
    @State private var launchAtLoginIssue: LaunchAtLoginIssue?

    private enum LaunchAtLoginIssue: Equatable {
        /// Registered, but the user has to allow it in System Settings.
        case needsApproval
        /// macOS refused; the system's own message.
        case failed(String)
    }
    /// Custom status-dot tooltip; the system `.help()` tooltip never fires in
    /// a popover of an inactive `.accessory` app.
    @State private var statusTipShown = false

    private static let cooldownSecs = 15

    var body: some View {
        let payload = controller.payload
        let t = L10n.resolve(setting: payload.lang)

        VStack(alignment: .leading, spacing: 10) {
            header(payload, t: t)
                .zIndex(1) // keep the status-dot tooltip bubble above the tiles
            if let error = payload.error {
                errorBanner(error, t: t)
            }
            if let version = payload.updateAvailable {
                updateNotice(t.updateFmt(version))
            }
            limitsTile(payload, t: t)
            todayTile(payload, t: t)
            settingsTile(payload, t: t)
            footer(payload, t: t)
            about
        }
        .padding(14)
        .frame(width: 340)
        .background(Palette.bg)
        .foregroundStyle(Palette.text)
        .font(.system(size: 13))
        .preferredColorScheme(.dark)
        // The login item can be switched in System Settings at any time, so
        // read its status anew whenever the panel opens.
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.willShowNotification)) { _ in
            launchAtLogin = SMAppService.mainApp.status == .enabled
            if launchAtLogin { launchAtLoginIssue = nil }
        }
    }

    // MARK: - Header

    private func header(_ payload: AppPayload, t: L10n.Table) -> some View {
        HStack(spacing: 7) {
            // Status dot: green = limits are flowing, red = an error. Status
            // line set-up / waiting are expected states, not failures: yellow
            // with their own tip, never red.
            let (dotColor, dotTip): (Color, String) = switch payload.error {
            case nil: (Palette.green, t.statusOk)
            case "statusline_setup": (Palette.yellow, t.statusSetup)
            case "statusline_waiting": (Palette.yellow, t.statusWaiting)
            default: (Palette.softRed, t.statusError)
            }
            // The bubble is drawn by us because system tooltips don't fire
            // for inactive apps. Hover target is the dot only (padded a bit
            // so the 9pt circle is comfortable to hit).
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)
                .padding(3)
                .contentShape(Rectangle())
                .padding(-3)
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.12)) { statusTipShown = hovering }
                }
                .overlay(alignment: .bottomLeading) {
                if statusTipShown {
                    Text(dotTip)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.text2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2F / 255),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.hairline))
                        .fixedSize()
                        .offset(y: 27)
                        .transition(.opacity)
                }
            }
            .zIndex(1)
            Text("ClaudeMeter")
                .font(.system(size: 13, weight: .semibold))
                .kerning(-0.1)
            Spacer()
            Text(payload.email ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Palette.text3)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Error / update banners

    private func errorBanner(_ code: String, t: L10n.Table) -> some View {
        // Status line set-up / waiting are informational (updateNotice's blue).
        // Set-up carries the button that performs it, a failed set-up one to retry.
        let info = code == "statusline_setup" || code == "statusline_waiting"
        let needsSetup = code != "statusline_waiting"
        let foreground = info ? Palette.softBlue : Palette.softRed
        let background = info ? Palette.blue.opacity(0.12) : Palette.red.opacity(0.12)
        return HStack(alignment: .center, spacing: 10) {
            Text(t.errorText(code))
                .font(.system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(foreground)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if needsSetup {
                Button(t.setupBtn) {
                    Task { await controller.installStatusline() }
                }
                .font(.system(size: 12))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(background, in: RoundedRectangle(cornerRadius: 8))
    }

    private func updateNotice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .lineSpacing(2)
            .foregroundStyle(Palette.softBlue)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Palette.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onTapGesture { NSWorkspace.shared.open(UpdateCheck.releasesPageURL) }
            .modifier(PointerCursor())
            .help(UpdateCheck.releasesPageURL.absoluteString)
    }

    // MARK: - Limits

    private func limitsTile(_ payload: AppPayload, t: L10n.Table) -> some View {
        tile {
            VStack(alignment: .leading, spacing: 12) {
                // Some plans have weekly limits but no 5-hour session limit:
                // once data has arrived without one, the row is dropped. Before
                // the first snapshot it stays as a placeholder.
                if payload.session != nil || !payload.hasLimitData {
                    limitRow(name: t.session, utilization: payload.session?.utilization,
                             resetsAt: payload.session?.resetsAt, t: t)
                }
                limitRow(name: t.weekly, utilization: payload.weekly?.utilization,
                         resetsAt: payload.weekly?.resetsAt, t: t)
            }
        }
    }

    /// One usage row: name + "41% used" (red at 90%+), a heat-tinted bar that
    /// fills with usage, and the reset countdown underneath.
    private func limitRow(name: String, utilization: Double?, resetsAt: Date?, t: L10n.Table) -> some View {
        let used = utilization.map { max(0, min(100, $0)) }
        let critical = (used ?? 0) >= 90
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 8)
                Text(used.map { t.usedFmt(L10n.percentText($0)) } ?? "–")
                    .font(.system(size: 12, weight: critical ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(critical ? Palette.red : Palette.text2)
            }
            .padding(.bottom, 6)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    if let used, used > 0 {
                        Capsule()
                            .fill(heat(used))
                            .frame(width: geo.size.width * used / 100)
                    }
                }
            }
            .frame(height: 5)

            if resetsAt != nil {
                // Countdowns tick without new data (30 s, as in main.js).
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(t.countdown(to: resetsAt, now: context.date))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.text3)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Today

    private func todayTile(_ payload: AppPayload, t: L10n.Table) -> some View {
        tile {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(t.today).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(L10n.totalCost(payload.totalCost))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.text2)
                }
                .padding(.bottom, 7)

                if payload.today.isEmpty {
                    Text(t.noUsage)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.text3)
                        .padding(.vertical, 4)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
                        ForEach(Array(payload.today.enumerated()), id: \.element.id) { index, row in
                            if index > 0 {
                                Rectangle()
                                    .fill(Palette.hairline)
                                    .frame(height: 1)
                                    .gridCellColumns(3)
                            }
                            GridRow {
                                // Long ids wrap instead of truncating, like
                                // the `td.model` cell in the web panel.
                                Text(modelName(row.model))
                                    .font(.system(size: 12))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(L10n.tokens(row.tokens))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(Palette.text2)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(L10n.cost(row.cost))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(Palette.text2)
                                    .gridColumnAlignment(.trailing)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
    }

    /// `r.model.replace(/^claude-/, "")` — the prefix is noise in a narrow table.
    private func modelName(_ model: String) -> String {
        model.hasPrefix("claude-") ? String(model.dropFirst("claude-".count)) : model
    }

    // MARK: - Settings

    private func settingsTile(_ payload: AppPayload, t: L10n.Table) -> some View {
        tile {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(t.refresh).font(.system(size: 12))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { payload.refreshSecs },
                        set: { controller.setRefreshSecs($0) }
                    )) {
                        ForEach(SettingsStore.allowedSecs, id: \.self) { secs in
                            Text(t.interval(secs)).tag(secs)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                HStack {
                    Text(t.lang).font(.system(size: 12))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { payload.lang },
                        set: { controller.setLang($0) }
                    )) {
                        Text(t.langAuto).tag("auto")
                        Text("Türkçe").tag("tr")
                        Text("English").tag("en")
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { launchAtLogin },
                        set: { setLaunchAtLogin($0) }
                    )) {
                        Text(t.autostart).font(.system(size: 12))
                    }
                    .toggleStyle(.checkbox)
                    if let issue = launchAtLoginIssue {
                        launchAtLoginNote(issue, t: t)
                    }
                }
                if payload.statuslineInstalled {
                    HStack {
                        Text(t.connection).font(.system(size: 12))
                        Spacer()
                        Button(t.removeBtn) {
                            Task { await controller.uninstallStatusline() }
                        }
                        .font(.system(size: 12))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .font(.system(size: 12))
        }
    }

    /// Registers/unregisters the app as a login item. macOS ties the
    /// registration to this copy of the app, so the toggle always reflects
    /// the service's actual status afterwards, and when the change didn't
    /// take, the reason is shown instead of the click silently bouncing back.
    @MainActor
    private func setLaunchAtLogin(_ enabled: Bool) {
        var failure: String?
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            failure = error.localizedDescription
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        if enabled, status == .requiresApproval {
            launchAtLoginIssue = .needsApproval
        } else if let failure, launchAtLogin != enabled {
            launchAtLoginIssue = .failed(failure)
        } else {
            launchAtLoginIssue = nil
        }
    }

    private func launchAtLoginNote(_ issue: LaunchAtLoginIssue, t: L10n.Table) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let inApplications = Bundle.main.bundlePath.contains("/Applications/")
            let text: String = switch issue {
            case .needsApproval: t.autostartApproval
            case .failed(let message): inApplications ? t.autostartFailed(message) : t.autostartMove
            }
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Palette.yellow)
                .lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
            if issue == .needsApproval {
                Button(t.autostartOpenSettings) { SMAppService.openSystemSettingsLoginItems() }
                    .font(.system(size: 12))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Footer

    private func footer(_ payload: AppPayload, t: L10n.Table) -> some View {
        HStack {
            Text(payload.updatedAt.map { t.updated(t.timeOfDay($0)) } ?? "")
                .font(.system(size: 11))
                .foregroundStyle(Palette.text3)
            Spacer()
            HStack(spacing: 7) {
                Button(cooldown > 0 ? "\(t.refreshBtn) (\(cooldown))" : t.refreshBtn) {
                    startRefresh()
                }
                .disabled(cooldown > 0)
                .monospacedDigit()

                Button(t.quitBtn) { NSApp.terminate(nil) }
                    .foregroundStyle(Palette.softRed)
            }
            .font(.system(size: 12))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }

    /// Manual refresh with a 15 s cooldown counted down on the button label.
    @MainActor
    private func startRefresh() {
        guard cooldown == 0 else { return }
        Task { await controller.refresh() }
        cooldown = Self.cooldownSecs
        cooldownTask?.cancel()
        // Explicitly main-actor: the loop drives SwiftUI state every second.
        cooldownTask = Task { @MainActor in
            while cooldown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                cooldown -= 1
            }
        }
    }

    // MARK: - About

    private var about: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Text("ClaudeMeter v\(AppInfo.version)")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.text3)
            }
            // An explicit, link-colored "GitHub" on its own line so the repo
            // link is discoverable instead of hiding behind the whole row.
            Text("GitHub")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Palette.softBlue)
                .underline()
                .contentShape(Rectangle())
                .onTapGesture { NSWorkspace.shared.open(AppInfo.repoURL) }
                .modifier(PointerCursor())
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    // MARK: - Building blocks

    /// Shows the pointing-hand cursor while hovering a clickable element —
    /// SwiftUI has no built-in cursor control on macOS.
    private struct PointerCursor: ViewModifier {
        func body(content: Content) -> some View {
            content.onHover { hovering in
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
    }

    private func tile<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Palette.tile, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Palette.hairline, lineWidth: 1))
    }

    /// Heat scale color for a 0–100 utilization, shared with the tray gauge.
    private func heat(_ utilization: Double) -> Color {
        let rgba = HeatScale.color(usedFraction: utilization / 100)
        return Color(
            red: Double(rgba.r) / 255,
            green: Double(rgba.g) / 255,
            blue: Double(rgba.b) / 255,
            opacity: Double(rgba.a) / 255
        )
    }
}
