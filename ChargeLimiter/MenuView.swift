import AppKit
import Combine
import SwiftUI

struct MenuView: View {
    // Receive the shared viewModel from the parent.
    @ObservedObject var viewModel: MenuViewModel
    @ObservedObject private var keepAlive = KeepAliveManager.shared
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var notifications = NotificationManager.shared

    @State private var installInProgress = false
    @AppStorage(MenuBarIconSettings.showIconKey) private var showIcon = true
    @AppStorage(MenuBarIconSettings.showPercentageKey) private var showPercentage = true
    @AppStorage(MenuBarIconSettings.verticalKey) private var verticalBattery = false
    @AppStorage(MenuBarIconSettings.keepAliveIconKey) private var keepAliveIcon: KeepAliveIcon = .coffee
    @AppStorage(MenuBarIconSettings.rightClickActionKey) private var rightClickAction: MenuBarRightClickAction = .openMenu
    @AppStorage(NotificationSettings.chargeLimitReachedKey) private var notifyChargeLimitReached = true
    @AppStorage(NotificationSettings.topUpCompleteKey) private var notifyTopUpComplete = true
    @AppStorage(NotificationSettings.keepAliveExpiredKey) private var notifyKeepAliveExpired = true
    @AppStorage(NotificationSettings.playSoundKey) private var notifyPlaySound = true
    @State private var uninstallInProgress = false

    var body: some View {
        VStack(alignment: .leading) {
            // Display the current battery percentage.
            Text(String(format: "Battery: %.0f%%", viewModel.batteryLevel))
                .padding(.horizontal)
                .padding(.top)

            if NativeChargeLimit.isActive {
                Text(macOSLimitLabel)
                    .padding(.horizontal)
            }

            if let label = energyModeLabel {
                Text(label)
                    .padding(.horizontal)
            }

            Divider()

            // A toggle switch to enable or disable the charging limit.
            Toggle(isOn: $viewModel.isChargeLimitEnabled) {
                Text("Limit charging to \(Int(viewModel.limitTarget))%")
            }
            .padding(.horizontal)

            // Configure target in 5% steps (50%...95%).
            HStack {
                // Text("Target")
                // Spacer()
                Menu("Set target") {
                    ForEach(Array(stride(from: 50, through: 95, by: 5)), id: \.self) { v in
                        Button("\(v)%") { viewModel.limitTarget = Double(v) }
                    }
                }
            }
            .padding(.horizontal)

            // A button to allow the battery to charge fully to 100% one time.
            Button(viewModel.isToppingUp ? "Cancel Top Up" : "Top Up to 100%") {
                if viewModel.isToppingUp {
                    viewModel.cancelTopUp()
                } else {
                    viewModel.topUp()
                }
            }
            .padding([.horizontal, .top])

            Divider()

            ForEach(KeepAliveMode.allCases) { item in
                Toggle(
                    keepAliveTitle(for: item),
                    isOn: Binding(
                        get: { keepAlive.mode == item },
                        set: { enabled in keepAlive.setMode(item, enabled: enabled) }
                    )
                )
                .padding(.horizontal)
            }

            durationMenu("Keep Alive For", selected: keepAlive.activeDuration) { duration in
                if let duration { keepAlive.setDuration(duration) } else { keepAlive.disable() }
            }

            Toggle(
                isOn: Binding(
                    get: { keepAlive.isPreventingLidSleep },
                    set: { enabled in keepAlive.setPreventLidSleep(enabled) }
                )
            ) {
                lidSleepTitle
            }
            .padding(.horizontal)

            durationMenu("Prevent Lid Sleep For", selected: keepAlive.lidSleepDuration) { duration in
                if let duration {
                    keepAlive.setLidSleepDuration(duration)
                } else {
                    keepAlive.setPreventLidSleep(false)
                }
            }

            Divider()

            if let energy = viewModel.energyModes {
                Menu("Energy Mode") {
                    ForEach(EnergyModeSource.allCases) { source in
                        Section(source.title) {
                            ForEach(energy.supported) { mode in
                                Toggle(mode.title, isOn: Binding(
                                    get: { energy.mode(for: source) == mode },
                                    set: { if $0 { viewModel.setEnergyMode(mode, for: source) } }
                                ))
                            }
                        }
                    }
                }
                .padding(.horizontal)
            }

            // The icon and the percentage can each be hidden, but not both.
            Menu("Menu Bar Icon") {
                Toggle("Show Battery Icon", isOn: $showIcon)
                    .disabled(showIcon && !showPercentage)
                Toggle("Show Percentage", isOn: $showPercentage)
                    .disabled(showPercentage && !showIcon)
                Section("Battery") {
                    Toggle("Horizontal", isOn: Binding(
                        get: { !verticalBattery }, set: { if $0 { verticalBattery = false } }))
                    Toggle("Vertical", isOn: Binding(
                        get: { verticalBattery }, set: { if $0 { verticalBattery = true } }))
                }
                .disabled(!showIcon)
                Section("Keep Alive") {
                    ForEach(KeepAliveIcon.allCases) { icon in
                        Toggle(isOn: Binding(
                            get: { keepAliveIcon == icon },
                            set: { if $0 { keepAliveIcon = icon } }
                        )) {
                            Label(icon.title, systemImage: icon.symbolName)
                        }
                    }
                }
                Section("Right-Click") {
                    ForEach(MenuBarRightClickAction.allCases) { action in
                        Toggle(action.title, isOn: Binding(
                            get: { rightClickAction == action },
                            set: { if $0 { rightClickAction = action } }
                        ))
                    }
                }
            }
            .padding(.horizontal)

            Menu("Notifications") {
                Toggle("Charge Limit Reached", isOn: notificationToggleBinding($notifyChargeLimitReached))
                Toggle("Top Up Complete", isOn: notificationToggleBinding($notifyTopUpComplete))
                Toggle("Keep Alive Timer Ended", isOn: notificationToggleBinding($notifyKeepAliveExpired))
                Divider()
                Toggle("Play Sound", isOn: $notifyPlaySound)
                if notifications.isPermissionDenied {
                    Divider()
                    Text("Notifications Disabled in System Settings")
                        .foregroundStyle(.secondary)
                    Button("Open Notification Settings…") {
                        notifications.openSystemSettings()
                    }
                }
            }
            .padding(.horizontal)

            Divider()

            // Start ChargeLimiter at login, so the limit applies without opening the app by hand.
            Toggle("Launch at Login", isOn: launchAtLoginBinding)
                .padding(.horizontal)

            Divider()

            Menu("About ChargeLimiter") {
                Button("About ChargeLimiter") { AboutPanel.show() }

                Divider()

                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                Toggle("Check for Updates Automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ))

                Divider()

                if viewModel.helperInstalled {
                    Text("Helper: Installed")
                        .foregroundStyle(.secondary)
                } else {
                    Button("Install Helper…") { confirmInstallHelper() }
                    .disabled(installInProgress)
                }

                Divider()

                Button("Send Test Notification") {
                    notifications.sendTestNotification()
                }

                Divider()

                Button("Uninstall ChargeLimiter…") { confirmUninstall() }
                    .disabled(uninstallInProgress)
            }
            .padding(.horizontal)

            Divider()

            // A button to quit the application.
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .padding([.horizontal, .bottom])
        }
        // The user can also change it in System Settings › Login Items: re-read it on each open.
        .onAppear {
            viewModel.launchAtLoginEnabled = LaunchAtLoginManager.isEnabled()
            viewModel.refreshMacOSLimit()
            viewModel.refreshEnergyModes()
            notifications.refreshAuthorizationStatus()
        }
    }

    private static let lidSleepMenuIcon: NSImage = {
        let content = Image(systemName: "bolt.fill")
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(nsColor: .systemRed))
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage(size: NSSize(width: 16, height: 16))
        image.isTemplate = false
        return image
    }()

    /// The icon is part of the text because a menu always puts a label's icon before its title.
    /// Such a title doesn't get the menu's font by itself.
    private var lidSleepTitle: Text {
        let title = keepAlive.lidSleepRemainingLabel.map { "Prevent Lid Sleep (\($0))" } ?? "Prevent Lid Sleep"
        let icon = Text(Image(nsImage: Self.lidSleepMenuIcon)).baselineOffset(-2)
        return Text("\(title) \(icon)").font(Font(NSFont.menuFont(ofSize: 0)))
    }

    /// A submenu of durations. Choosing the ticked one again turns it off: `select(nil)`.
    private func durationMenu(
        _ title: String, selected: KeepAliveDuration?, select: @escaping (KeepAliveDuration?) -> Void
    ) -> some View {
        func item(_ duration: KeepAliveDuration) -> some View {
            Toggle(duration.title, isOn: Binding(
                get: { selected == duration },
                set: { select($0 ? duration : nil) }
            ))
        }
        return Menu(title) {
            item(.indefinitely)
            Divider()
            ForEach(KeepAliveDuration.timedPresets) { item($0) }
        }
        .padding(.horizontal)
    }

    private func keepAliveTitle(for item: KeepAliveMode) -> String {
        if keepAlive.mode == item, let remaining = keepAlive.remainingLabel {
            return "\(item.title) (\(remaining))"
        }
        return item.title
    }

    /// "Energy Mode: Low Power", or both modes when battery and adapter differ.
    private var energyModeLabel: String? {
        guard let energy = viewModel.energyModes,
              let battery = energy.battery, let adapter = energy.adapter
        else { return nil }
        if battery == adapter { return "Energy Mode: \(battery.title)" }
        return "Energy Mode: \(battery.title) on battery, \(adapter.title) on adapter"
    }

    private var macOSLimitLabel: String {
        if let pending = viewModel.pendingLimit {
            return pending == 100 ? "Charge Limit: switching off…" : "Charge Limit: changing to \(pending)%…"
        }
        switch viewModel.macOSLimit {
        case nil: return "Charge Limit: unknown (on battery)"
        case 100?: return "Charge Limit: none"
        case let limit?: return "Charge Limit: \(limit)%"
        }
    }

    private func confirmInstallHelper() {
        Alerts.confirm(
            "Install the privileged helper?",
            "ChargeLimiter needs it to switch charging on and off.",
            button: "Install Helper"
        ) {
            installInProgress = true
            viewModel.installHelper { result in
                installInProgress = false
                switch result {
                case .success:
                    Alerts.inform("Helper Installed", "The privileged helper was installed successfully.")
                case let .failure(error):
                    Alerts.inform("Installation Failed", error.localizedDescription)
                }
            }
        }
    }

    private func confirmUninstall() {
        Alerts.confirm(
            "Uninstall ChargeLimiter?",
            "Charging is switched back on, then the helper, its launch daemon and the app are removed. macOS asks for an administrator password.",
            button: "Uninstall",
            destructive: true
        ) {
            uninstallInProgress = true
            viewModel.uninstall { error in
                uninstallInProgress = false
                if let error {
                    Alerts.inform("Uninstall Failed", error.localizedDescription)
                }
            }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { viewModel.launchAtLoginEnabled },
            set: { newValue in
                do {
                    try LaunchAtLoginManager.setEnabled(newValue)
                } catch {
                    Alerts.inform("Unable to Update Launch at Login", error.localizedDescription)
                }
                viewModel.launchAtLoginEnabled = LaunchAtLoginManager.isEnabled()
            }
        )
    }

    private func notificationToggleBinding(_ storage: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { storage.wrappedValue },
            set: { newValue in
                storage.wrappedValue = newValue
                if newValue {
                    notifications.requestAuthorizationIfNeeded()
                }
            }
        )
    }
}

@MainActor
class MenuViewModel: ObservableObject {
    @Published var batteryLevel: Double = 0
    @Published var isCharging: Bool = false
    @Published var helperInstalled: Bool = PrivilegedHelperManager.shared.isHelperInstalled
    @Published var launchAtLoginEnabled: Bool = LaunchAtLoginManager.isEnabled()
    /// macOS 27+: the limit macOS reports (100 = none), nil while unknown or on battery power.
    @Published var macOSLimit: Int?
    /// macOS 27+: a limit ChargeLimiter has asked for that macOS hasn't applied yet (100 = none).
    /// PowerUIAgent re-reads the setting at once but only applies it at its next check, which
    /// comes about once a minute or when the power source changes.
    @Published var pendingLimit: Int?
    private var pendingLimitTimer: Timer?
    /// Energy Mode for battery and adapter power; nil until read, or if this Mac has none.
    @Published var energyModes: EnergyModeSettings?
    @Published var isChargeLimitEnabled: Bool = false {
        didSet {
            // When the user flips the toggle, apply the new setting.
            UserDefaults.standard.set(isChargeLimitEnabled, forKey: "ChargeLimiter.enabled")
            if isChargeLimitEnabled {
                chargeLimitNotified = batteryLevel >= limitTarget
            }
            applyChargeLimitState()
        }
    }

    private var batteryManager = BatteryManager()
    /// Saved, so a Top Up survives ChargeLimiter quitting or restarting (an update, a reboot);
    /// otherwise it would come back with the limit off for good.
    @Published var isToppingUp = UserDefaults.standard.bool(forKey: "ChargeLimiter.toppingUp") {
        didSet { UserDefaults.standard.set(isToppingUp, forKey: "ChargeLimiter.toppingUp") }
    }
    /// macOS 27+: whether the adapter has been connected since Top Up started.
    private var topUpSawAdapter = UserDefaults.standard.bool(forKey: "ChargeLimiter.topUpSawAdapter") {
        didSet { UserDefaults.standard.set(topUpSawAdapter, forKey: "ChargeLimiter.topUpSawAdapter") }
    }
    /// Prevents repeating the Top Up Complete notification while staying plugged in at 100% on macOS 27+.
    private var topUpNotified = UserDefaults.standard.bool(forKey: "ChargeLimiter.topUpNotified") {
        didSet { UserDefaults.standard.set(topUpNotified, forKey: "ChargeLimiter.topUpNotified") }
    }
    /// Prevents repeating the Charge Limit Reached notification until the battery drops below the resume threshold.
    private var chargeLimitNotified = false
    @Published var limitTarget: Double = {
        let stored = UserDefaults.standard.double(forKey: "ChargeLimiter.limitTarget")
        return stored == 0 ? 75 : stored
    }() {
        didSet {
            // Snap to 5% increments and persist.
            let snapped = Double(Int(limitTarget / 5.0) * 5)
            if snapped != limitTarget { limitTarget = snapped; return }
            UserDefaults.standard.set(limitTarget, forKey: "ChargeLimiter.limitTarget")
            chargeLimitNotified = batteryLevel >= limitTarget
            if isChargeLimitEnabled {
                if NativeChargeLimit.isActive { applyNativeLimit() } else { updateChargingLogic() }
            }
        }
    }
    private let resumeGap: Double = 2  // Resume charging once we drop this much below the limit

    init() {
        // Fetch the initial state asynchronously on the main thread.
        // This gives the UI time to set up before the first value arrives.
        DispatchQueue.main.async {
            let (level, isCharging) = self.batteryManager.getBatteryStatus()
            self.batteryLevel = level
            self.isCharging = isCharging
            self.chargeLimitNotified = level >= self.limitTarget
            // Restore last enabled state after loading initial battery status
            let savedEnabled = UserDefaults.standard.object(forKey: "ChargeLimiter.enabled") as? Bool ?? false
            // A Top Up only makes sense with the limit off; drop a stale one.
            if savedEnabled {
                self.isToppingUp = false
                self.topUpNotified = false
            }
            self.isChargeLimitEnabled = savedEnabled
        }

        batteryManager.start { [weak self] level, isCharging in
            guard let self = self else { return }
            self.batteryLevel = level
            self.isCharging = isCharging
            self.updateChargingLogic()
            // Keeps the menu's "Charge Limit" line current after plugging in or unplugging (onAppear of a
            // native menu doesn't run every time the menu opens).
            self.refreshMacOSLimit()
            self.refreshEnergyModes()
        }
    }

    /// Removes ChargeLimiter from this Mac and quits. Calls back only if it didn't happen:
    /// with nil when the user cancelled the password prompt, otherwise with the error.
    func uninstall(completion: @escaping (Error?) -> Void) {
        // The login item belongs to this bundle, so it's removed while the bundle still exists,
        // and restored if the uninstall doesn't go ahead.
        let wasLaunchingAtLogin = LaunchAtLoginManager.isEnabled()
        try? LaunchAtLoginManager.setEnabled(false)

        // Restore any active Prevent Lid Sleep setting while the helper is still installed.
        KeepAliveManager.shared.restoreForTermination {
            // macOS 27+: the limit lives in macOS and would outlast the app, so remove it first.
            if NativeChargeLimit.isActive && NativeChargeLimit.limitWasSetByApp {
                NativeChargeLimit.disable { _ in
                    self.uninstallKeepingLoginItem(wasLaunchingAtLogin, completion: completion)
                }
            } else {
                self.uninstallKeepingLoginItem(wasLaunchingAtLogin, completion: completion)
            }
        }
    }

    private func uninstallKeepingLoginItem(
        _ wasLaunchingAtLogin: Bool, completion: @escaping (Error?) -> Void
    ) {
        PrivilegedHelperManager.shared.uninstallEverything { result in
            switch result {
            case .success:
                if let domain = Bundle.main.bundleIdentifier {
                    UserDefaults.standard.removePersistentDomain(forName: domain)
                }
                NSApplication.shared.terminate(nil)
            case let .failure(error):
                if wasLaunchingAtLogin { try? LaunchAtLoginManager.setEnabled(true) }
                self.launchAtLoginEnabled = LaunchAtLoginManager.isEnabled()
                if case PrivilegedHelperManager.UninstallError.cancelled = error {
                    completion(nil)
                } else {
                    completion(error)
                }
            }
        }
    }

    func topUp() {
        print("Top Up requested.")
        topUpSawAdapter = false
        topUpNotified = false
        isToppingUp = true
        isChargeLimitEnabled = false  // Allow charging
    }

    func cancelTopUp() {
        print("Top Up cancelled by user.")
        isToppingUp = false
        topUpNotified = false
        isChargeLimitEnabled = true  // Reinstate limit immediately
    }

    private func updateChargingLogic() {
        // This is the core logic of the app.
        guard isChargeLimitEnabled else {
            // If the limit is disabled, we don't need to do anything unless we just topped up.
            guard isToppingUp else { return }
            if NativeChargeLimit.isActive {
                if batteryLevel >= 99 && !topUpNotified {
                    topUpNotified = true
                    NotificationManager.shared.notifyTopUpComplete(
                        limitPercent: Int(limitTarget),
                        limitReenabled: false
                    )
                }
                // macOS drains the battery down to its limit while plugged in, so turning the
                // limit back on at 100% would undo the top up. It comes back once the Mac has
                // been unplugged instead (and is only enforced on adapter power anyway).
                if NativeChargeLimit.isOnAdapterPower {
                    topUpSawAdapter = true
                } else if topUpSawAdapter {
                    isToppingUp = false
                    topUpNotified = false
                    isChargeLimitEnabled = true
                }
            } else if batteryLevel >= 99 {
                isToppingUp = false
                topUpNotified = false
                isChargeLimitEnabled = true  // Re-enable the limit after topping up.
                NotificationManager.shared.notifyTopUpComplete(
                    limitPercent: Int(limitTarget),
                    limitReenabled: true
                )
            }
            return
        }

        let resumeThreshold = max(0, limitTarget - resumeGap)
        let stopThreshold = min(100, limitTarget)

        if batteryLevel <= resumeThreshold {
            chargeLimitNotified = false
        } else if batteryLevel >= stopThreshold && !chargeLimitNotified {
            chargeLimitNotified = true
            NotificationManager.shared.notifyChargeLimitReached(limitPercent: Int(limitTarget))
        }

        // macOS 27+: the firmware enforces macOS's own limit; nothing to switch here.
        if NativeChargeLimit.isActive { return }

        // If the limit is enabled, check the battery level using our hysteresis window.
        let currentlyLimited = PrivilegedHelperManager.shared.chargingWasLimited

        if batteryLevel <= resumeThreshold && currentlyLimited {
            print("Battery <= \(resumeThreshold)% with limit active, enabling charging.")
            PrivilegedHelperManager.shared.setChargeLimit(enabled: false) { success in
                if !success { print("Failed to enable charging.") }
            }
        } else if batteryLevel >= stopThreshold && !currentlyLimited {
            print("Battery >= \(stopThreshold)% with limit idle, disabling charging.")
            PrivilegedHelperManager.shared.setChargeLimit(enabled: true) { success in
                if !success { print("Failed to disable charging.") }
            }
        }
    }

    private func applyChargeLimitState() {
        if NativeChargeLimit.isActive {
            applyNativeLimit()
            return
        }
        if isChargeLimitEnabled {
            // If the user enables the limit manually, cancel any ongoing top up.
            if isToppingUp {
                isToppingUp = false
                topUpNotified = false
            }
            // If the user just enabled the limit, check if we need to disable charging now.
            let stopThreshold = min(100, limitTarget)
            if batteryLevel >= stopThreshold {
                print("Charge limit enabled by user, disabling charging (>=\(stopThreshold)%).")
                PrivilegedHelperManager.shared.setChargeLimit(enabled: true) { success in
                    if !success { print("Failed to disable charging.") }
                }
            }
        } else {
            // If the user disabled the limit, ensure charging is enabled.
            print("Charge limit disabled by user, enabling charging.")
            PrivilegedHelperManager.shared.setChargeLimit(enabled: false) { success in
                if !success { print("Failed to enable charging.") }
            }
        }
    }

    /// macOS 27+: sets macOS's own limit to the target, or removes the limit ChargeLimiter set
    /// (never one the user chose in System Settings).
    private func applyNativeLimit() {
        if isChargeLimitEnabled {
            if isToppingUp {
                isToppingUp = false
                topUpNotified = false
            }
            let percent = Int(limitTarget)
            PrivilegedHelperManager.shared.setNativeChargeLimit(percent) { [weak self] ok, error in
                if ok {
                    NativeChargeLimit.limitWasSetByApp = true
                    self?.watchForAppliedLimit(percent)
                } else {
                    print("Setting the macOS charge limit failed: \(error ?? "unknown error")")
                    self?.refreshMacOSLimit()
                }
            }
        } else if NativeChargeLimit.limitWasSetByApp {
            NativeChargeLimit.disable { [weak self] ok in
                if ok { self?.watchForAppliedLimit(100) } else { self?.refreshMacOSLimit() }
            }
        }
    }

    /// Reads the Energy Mode settings (they can also be changed in System Settings).
    func refreshEnergyModes() {
        DispatchQueue.global(qos: .utility).async {
            let settings = EnergyModeSettings.read()
            DispatchQueue.main.async {
                if self.energyModes != settings { self.energyModes = settings }
            }
        }
    }

    func setEnergyMode(_ mode: EnergyMode, for source: EnergyModeSource) {
        guard let settings = energyModes, settings.mode(for: source) != mode else { return }
        PrivilegedHelperManager.shared.setEnergyMode(mode, key: settings.key, source: source) {
            [weak self] ok, error in
            if !ok {
                Alerts.inform(
                    "Couldn't change the energy mode",
                    error ?? "The privileged helper didn't respond.")
            }
            self?.refreshEnergyModes()
        }
    }

    /// Reads the limit macOS reports (it can take a little while to show a new one).
    func refreshMacOSLimit() {
        guard NativeChargeLimit.isActive else { return }
        DispatchQueue.global(qos: .utility).async {
            let limit = NativeChargeLimit.currentLimit()
            DispatchQueue.main.async {
                self.macOSLimit = limit
                if limit != nil, limit == self.pendingLimit { self.stopWatchingForAppliedLimit() }
            }
        }
    }

    /// Shows the new limit as pending, and checks every 5 seconds until macOS reports it (or
    /// gives up after 3 minutes; on battery power macOS reports no limit at all).
    private func watchForAppliedLimit(_ limit: Int) {
        stopWatchingForAppliedLimit()
        pendingLimit = limit
        let deadline = Date().addingTimeInterval(180)
        pendingLimitTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Date() > deadline { self.stopWatchingForAppliedLimit() } else { self.refreshMacOSLimit() }
            }
        }
        refreshMacOSLimit()
    }

    private func stopWatchingForAppliedLimit() {
        pendingLimitTimer?.invalidate()
        pendingLimitTimer = nil
        pendingLimit = nil
    }

    func installHelper(completion: @escaping (Result<Void, Error>) -> Void) {
        PrivilegedHelperManager.shared.installHelper { [weak self] ok in
            DispatchQueue.main.async {
                self?.helperInstalled = PrivilegedHelperManager.shared.isHelperInstalled
                if ok {
                    completion(.success(()))
                } else {
                    completion(.failure(NSError(
                        domain: "ChargeLimiter", code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Failed to install the privileged helper."]
                    )))
                }
            }
        }
    }

}

/// The standard About panel, filled in. A menu bar app is never the active app, so it's
/// activated first: otherwise the panel opens behind the other apps' windows.
enum AboutPanel {
    static let repositoryURL = URL(string: "https://github.com/larspehrsson/chargelimiter")!

    static func show() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

        let credits = NSMutableAttributedString(
            string: "Stops your Mac's battery charging at the level you choose, to reduce battery wear.\n\n",
            attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph])
        credits.append(NSAttributedString(
            string: "github.com/larspehrsson/chargelimiter",
            attributes: [.font: small, .link: repositoryURL, .paragraphStyle: paragraph]))

        let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            .init(rawValue: "Copyright"): "© 2025–2026 Lars Pehrsson",
        ])
        // activate() is only a request macOS may turn down while another app is in use: raise
        // the panel itself (the window that just appeared, or the one already open).
        let panel = NSApp.windows.first { !windowsBefore.contains(ObjectIdentifier($0)) }
            ?? NSApp.windows.first { $0.isVisible && $0 is NSPanel }
        bringToFront(panel)
    }
}

/// Puts a window in front of other apps' windows even when macOS declines to activate the app.
func bringToFront(_ window: NSWindow?) {
    guard let window else { return }
    window.orderFrontRegardless()
    window.makeKey()
}

/// Alerts shown with AppKit. The menu is a native menu (MenuBarExtra's default style), where
/// SwiftUI's .alert and .confirmationDialog never appear. Shown once the menu has closed,
/// with the app activated, since a menu bar app is never frontmost by itself.
enum Alerts {
    static func inform(_ title: String, _ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            runInFront(alert)
        }
    }

    /// runModal() orders the alert in front of this app's windows only; once the modal session
    /// has started, raise it above the other apps' windows too.
    @discardableResult
    private static func runInFront(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        RunLoop.main.perform(inModes: [.modalPanel]) { bringToFront(alert.window) }
        return alert.runModal()
    }

    static func confirm(
        _ title: String, _ message: String, button: String, destructive: Bool = false,
        onConfirm: @escaping () -> Void
    ) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.alertStyle = destructive ? .critical : .informational
            let confirm = alert.addButton(withTitle: button)
            confirm.hasDestructiveAction = destructive
            alert.addButton(withTitle: "Cancel")
            if runInFront(alert) == .alertFirstButtonReturn { onConfirm() }
        }
    }
}
