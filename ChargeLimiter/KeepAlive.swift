import AppKit
import Combine
import Foundation
import IOKit
import IOKit.pwr_mgt
import OSLog

private let keepAliveLog = Logger(subsystem: "au.pehrsson.ChargeLimiter", category: "keep-alive")

/// How Keep Alive prevents sleep:
/// - `preventSleep`: holds `PreventUserIdleSystemSleep` only, keeping the Mac, network, SSH and
///   background agents running while still letting the display dim, turn off and lock.
/// - `keepScreenOn`: holds both `PreventUserIdleDisplaySleep` and `PreventUserIdleSystemSleep`,
///   keeping the display awake as well.
enum KeepAliveMode: String, CaseIterable, Identifiable {
    case preventSleep
    case keepScreenOn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preventSleep: "Prevent Sleep"
        case .keepScreenOn: "Keep Screen On"
        }
    }
}

/// Icons that can be shown in the menu bar while Keep Alive is enabled.
enum KeepAliveIcon: String, CaseIterable, Identifiable {
    case coffee
    case pill
    case eye
    case sun
    case mug
    case lightbulb

    var id: String { rawValue }

    var title: String {
        switch self {
        case .coffee: "Coffee"
        case .pill: "Pill"
        case .eye: "Eye"
        case .sun: "Sun"
        case .mug: "Mug"
        case .lightbulb: "Lightbulb"
        }
    }

    var symbolName: String {
        switch self {
        case .coffee: "cup.and.heat.waves.fill"
        case .pill: "pill.fill"
        case .eye: "eye.fill"
        case .sun: "sun.max.fill"
        case .mug: "mug.fill"
        case .lightbulb: "lightbulb.fill"
        }
    }

    /// Optical font size so each symbol matches the 18pt menu bar battery icon's visual weight.
    var menuBarFontSize: CGFloat {
        switch self {
        case .coffee: 12.5
        case .pill: 12
        case .eye: 12
        case .sun: 13
        case .mug: 12
        case .lightbulb: 12.5
        }
    }
}

/// How long a Keep Alive session stays active before switching itself off.
enum KeepAliveDuration: Equatable, Identifiable {
    case indefinitely
    case minutes(Int)

    static let timedPresets: [KeepAliveDuration] = [
        .minutes(15),
        .minutes(30),
        .minutes(60),
        .minutes(120),
        .minutes(240),
        .minutes(480),
    ]

    var id: Int {
        switch self {
        case .indefinitely: 0
        case let .minutes(m): m
        }
    }

    var title: String {
        switch self {
        case .indefinitely:
            return "Indefinitely"
        case let .minutes(m) where m < 60:
            return "\(m) Minutes"
        case .minutes(60):
            return "1 Hour"
        case let .minutes(m):
            return "\(m / 60) Hours"
        }
    }
}

/// Manages IOKit idle-sleep and display-sleep assertions (either indefinitely or for a preset
/// duration), as well as the independent `Prevent Lid Sleep` (`pmset -a disablesleep`) toggle.
/// User-space assertions are reclaimed automatically by macOS. `SleepDisabled` outlives the app, so
/// if the app turned it on, it's turned off again on quit, or on the next launch after a crash.
/// If something else turned it on, it's shown in the menu but left alone on quit.
final class KeepAliveManager: ObservableObject {
    static let shared = KeepAliveManager()

    private static let lastModeKey = "ChargeLimiter.keepAlive.lastMode"
    private static let managingSleepDisabledKey = "ChargeLimiter.keepAlive.managingSleepDisabled"

    @Published private(set) var mode: KeepAliveMode?
    @Published private(set) var activeDuration: KeepAliveDuration?
    @Published private(set) var remainingLabel: String?
    /// Independent of `mode` so the user can combine e.g. `Keep Screen On` with `Prevent Lid Sleep`.
    @Published private(set) var isPreventingLidSleep = false {
        didSet { if !isPreventingLidSleep { clearLidSleepLimit() } }
    }
    /// Only set while Prevent Lid Sleep has a time limit, chosen in the menu or by another app.
    @Published private(set) var lidSleepRemainingLabel: String?

    /// How long Prevent Lid Sleep was asked to stay on in the menu. Nil while it's off, and while
    /// another app's time limit applies.
    var lidSleepDuration: KeepAliveDuration? {
        guard isPreventingLidSleep else { return nil }
        guard let lidSleepEndDate else { return .indefinitely }
        return lidSleepMenuLimit?.endDate == lidSleepEndDate ? lidSleepMenuLimit?.duration : nil
    }

    var isEnabled: Bool { mode != nil }

    /// True when `SleepDisabled` needs to be turned off via the privileged helper before quitting.
    var needsSleepRestoreOnQuit: Bool { isManagingSleepDisabled }

    /// True from when the app asks for `SleepDisabled` to change until it's confirmed to be off:
    /// while set, the app has to turn it off before it's done. Persisted, to survive a crash.
    private var isManagingSleepDisabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.managingSleepDisabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.managingSleepDisabledKey) }
    }

    private var lastUsedMode: KeepAliveMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Self.lastModeKey),
                  let saved = KeepAliveMode(rawValue: raw)
            else { return .keepScreenOn }
            return saved
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.lastModeKey)
        }
    }

    private var displayAssertionID: IOPMAssertionID?
    private var systemAssertionID: IOPMAssertionID?
    private var sleepDisableRequestID = 0
    /// What the app last asked the helper for. The live flag lags behind it.
    private var lastRequestedSleepDisabled: Bool?
    @Published private var lidSleepEndDate: Date?
    /// The time limit chosen in the menu. Requests from other apps never end it sooner.
    private var lidSleepMenuLimit: (duration: KeepAliveDuration, endDate: Date)?
    private var lidSleepTimers: [Timer] = []
    private var lidSleepActivity: NSObjectProtocol?
    private var endDate: Date?
    private var expirationTimer: Timer?
    private var countdownTimer: Timer?
    private var timerActivity: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    private init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkExpiration()
                self?.checkLidSleepLimit()
            }
        }

        if isManagingSleepDisabled {
            // A previous session turned SleepDisabled on and exited unexpectedly.
            keepAliveLog.info("Restoring SleepDisabled to 0 after previous session")
            requestSleepDisabled(false)
        } else if Self.isSystemSleepDisabled() {
            // Already on at startup (e.g. via `sudo pmset -a disablesleep 1`): reflect it in the
            // menu and menu bar icon, but leave it on when quitting.
            isPreventingLidSleep = true
            keepAliveLog.info("Detected SleepDisabled = 1 on startup; showing Prevent Lid Sleep as active")
        }
    }

    /// Reads the current system-wide `SleepDisabled` flag from IOKit (`IOPMrootDomain`).
    static func isSystemSleepDisabled() -> Bool {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPMrootDomain")
        )
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        let prop = IORegistryEntryCreateCFProperty(
            service, "SleepDisabled" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue()
        return (prop as? Bool) ?? ((prop as? NSNumber)?.boolValue ?? false)
    }

    /// Toggles `targetMode` on (indefinitely, or keeping any running timer when switching modes)
    /// or off when it is already the active mode.
    func toggleMode(_ targetMode: KeepAliveMode) {
        setMode(targetMode, enabled: mode != targetMode)
    }

    /// Toggles a specific Keep Alive mode on or off. Switching directly from one active mode to
    /// the other keeps any running duration timer intact.
    func setMode(_ targetMode: KeepAliveMode, enabled: Bool) {
        if enabled {
            lastUsedMode = targetMode
            if mode != nil {
                // Switch between Prevent Sleep and Keep Screen On while keeping the current timer.
                guard syncAssertions(for: targetMode) else { return }
                mode = targetMode
                keepAliveLog.info("Keep Alive switched to \(targetMode.rawValue, privacy: .public)")
            } else {
                enable(mode: targetMode, for: .indefinitely)
            }
        } else if mode == targetMode {
            disable()
        }
    }

    /// Starts or updates the duration for the active Keep Alive mode (or the last-used mode if off).
    func setDuration(_ duration: KeepAliveDuration) {
        enable(mode: mode ?? lastUsedMode, for: duration)
    }

    func enable(mode targetMode: KeepAliveMode, for duration: KeepAliveDuration = .indefinitely) {
        lastUsedMode = targetMode
        guard syncAssertions(for: targetMode) else { return }
        clearTimers()

        mode = targetMode
        activeDuration = duration

        switch duration {
        case .indefinitely:
            endDate = nil
            remainingLabel = nil
            keepAliveLog.info("Keep Alive (\(targetMode.rawValue, privacy: .public)) enabled indefinitely")

        case let .minutes(minutes):
            let interval = TimeInterval(minutes * 60)
            endDate = Date().addingTimeInterval(interval)
            updateRemainingLabel()

            // Keep App Nap from coalescing our expiration timer while this menu bar app has no windows.
            timerActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "ChargeLimiter Keep Alive countdown"
            )
            expirationTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkExpiration() }
            }
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkExpiration() }
            }
            keepAliveLog.info("Keep Alive (\(targetMode.rawValue, privacy: .public)) enabled for \(minutes, privacy: .public) minutes")
        }
    }

    func disable() {
        clearTimers()
        releaseAssertions()
        endDate = nil
        remainingLabel = nil
        activeDuration = nil
        if mode != nil {
            mode = nil
            keepAliveLog.info("Keep Alive disabled")
        }
    }

    // MARK: Prevent Lid Sleep (independent of KeepAliveMode)

    func togglePreventLidSleep() {
        setPreventLidSleep(!isPreventingLidSleep)
    }

    /// Turns Prevent Lid Sleep on for `duration`, or changes how long it stays on. Independent of
    /// the Keep Alive timer, so neither ends the other.
    func setLidSleepDuration(_ duration: KeepAliveDuration) {
        setPreventLidSleep(true)
        switch duration {
        case .indefinitely:
            clearLidSleepLimit()
            keepAliveLog.info("Prevent Lid Sleep has no time limit")
        case let .minutes(minutes):
            let endDate = Self.endDate(afterMinutes: minutes)
            startLidSleepLimit(until: endDate)
            lidSleepMenuLimit = (duration, endDate)
        }
    }

    /// Turns Prevent Lid Sleep on, and off again after `minutes`. For requests from other apps,
    /// which might never turn it off. A new request replaces the previous one's time limit, but
    /// doesn't cut short what was chosen in the menu.
    func preventLidSleep(forMinutes minutes: Int) {
        let endDate = Self.endDate(afterMinutes: minutes)
        if isPreventingLidSleep {
            // Without a limit it was turned on in the menu or outside the app.
            guard lidSleepEndDate != nil else {
                keepAliveLog.info("Prevent Lid Sleep is already on without a time limit; leaving it")
                return
            }
            let menuLimit = lidSleepMenuLimit
            startLidSleepLimit(until: max(endDate, menuLimit?.endDate ?? endDate))
            lidSleepMenuLimit = menuLimit
            return
        }

        setPreventLidSleep(true) { [weak self] in
            guard let self, let endDate = self.lidSleepEndDate else { return }
            NotificationManager.shared.notifyLidSleepPrevented(until: endDate)
        }
        startLidSleepLimit(until: endDate)
    }

    private static func endDate(afterMinutes minutes: Int) -> Date {
        Date().addingTimeInterval(TimeInterval(minutes * 60))
    }

    private func startLidSleepLimit(until endDate: Date) {
        clearLidSleepLimit()
        lidSleepEndDate = endDate
        // Keep App Nap from delaying the timers while this menu bar app has no windows.
        lidSleepActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "ChargeLimiter Prevent Lid Sleep countdown"
        )
        lidSleepTimers = [(endDate.timeIntervalSinceNow, false), (30, true)].map { interval, repeats in
            Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkLidSleepLimit() }
            }
        }
        checkLidSleepLimit()
        keepAliveLog.info("Prevent Lid Sleep limited until \(endDate, privacy: .public)")
    }

    private func checkLidSleepLimit() {
        guard let endDate = lidSleepEndDate else { return }
        guard Date() >= endDate else {
            let label = Self.remainingLabel(until: endDate)
            if lidSleepRemainingLabel != label { lidSleepRemainingLabel = label }
            return
        }
        keepAliveLog.info("Prevent Lid Sleep time limit reached")
        setPreventLidSleep(false) { [weak self] in
            guard self?.isPreventingLidSleep == false else { return }
            NotificationManager.shared.notifyLidSleepLimitReached()
        }
    }

    private func clearLidSleepLimit() {
        lidSleepTimers.forEach { $0.invalidate() }
        lidSleepTimers = []
        if lidSleepEndDate != nil { lidSleepEndDate = nil }
        lidSleepMenuLimit = nil
        if lidSleepRemainingLabel != nil { lidSleepRemainingLabel = nil }
        if let lidSleepActivity {
            ProcessInfo.processInfo.endActivity(lidSleepActivity)
            self.lidSleepActivity = nil
        }
    }

    /// `onSuccess` is also called if a newer request replaced this one: check the current state.
    func setPreventLidSleep(_ enabled: Bool, onSuccess: (() -> Void)? = nil) {
        guard enabled != isPreventingLidSleep else { return }
        isPreventingLidSleep = enabled
        keepAliveLog.info("Prevent Lid Sleep \(enabled ? "enabled" : "disabled", privacy: .public)")

        if enabled {
            // Something else already turned the flag on: nothing to change, now or on quit. The live
            // flag only tells us that if the app isn't turning it off, or hasn't just done so.
            if !isManagingSleepDisabled, lastRequestedSleepDisabled != false,
                Self.isSystemSleepDisabled()
            {
                DispatchQueue.main.async { onSuccess?() }
                return
            }
            requestSleepDisabled(true) { failure in
                guard let failure else {
                    onSuccess?()
                    return
                }
                Alerts.inform("Couldn't Prevent Lid Sleep", failure)
            }
        } else {
            requestSleepDisabled(false) { failure in
                guard let failure else {
                    onSuccess?()
                    return
                }
                Alerts.inform(
                    "Couldn't Restore Sleep Setting",
                    "\(failure)\n\nSleep is still disabled. To enable it in Terminal: sudo pmset -a disablesleep 0"
                )
            }
        }
    }

    /// Releases Keep Alive assertions and, if the app turned `SleepDisabled` on, turns it off
    /// again. Used when ChargeLimiter quits or uninstalls.
    func restoreForTermination(completion: (() -> Void)? = nil) {
        disable()
        guard isManagingSleepDisabled else {
            completion?()
            return
        }
        isPreventingLidSleep = false
        requestSleepDisabled(false) { _ in completion?() }
    }

    /// Asks the helper to set `SleepDisabled`. Always sends the request instead of comparing with
    /// the live flag first, which an earlier request may be about to change; the helper handles
    /// them in order, so the last one wins. Calls back with a message if it failed, and with nil
    /// if it succeeded or a newer request replaced it.
    private func requestSleepDisabled(
        _ disabled: Bool, completion: ((_ failure: String?) -> Void)? = nil
    ) {
        isManagingSleepDisabled = true
        lastRequestedSleepDisabled = disabled
        sleepDisableRequestID += 1
        let requestID = sleepDisableRequestID

        PrivilegedHelperManager.shared.setSleepDisabled(disabled) { [weak self] ok, error in
            guard let self, requestID == self.sleepDisableRequestID else {
                completion?(nil)
                return
            }
            if ok || Self.isSystemSleepDisabled() == disabled {
                if !disabled { self.isManagingSleepDisabled = false }
                keepAliveLog.info("Set SleepDisabled to \(disabled ? 1 : 0)")
                completion?(nil)
                return
            }

            keepAliveLog.error(
                "Failed to set SleepDisabled to \(disabled ? 1 : 0): \(error ?? "unknown", privacy: .public)"
            )
            // The flag still has its old value. If it couldn't be turned off, the app stays
            // responsible for it and tries again on quit and on the next launch.
            self.lastRequestedSleepDisabled = nil
            if disabled { self.isManagingSleepDisabled = false }
            self.isPreventingLidSleep = !disabled
            completion?(error ?? "The privileged helper didn't respond.")
        }
    }

    private func checkExpiration() {
        guard let endDate else { return }
        if Date() >= endDate {
            let expiredMode = mode
            let expiredDuration = activeDuration
            keepAliveLog.info("Keep Alive duration elapsed")
            disable()
            NotificationManager.shared.notifyKeepAliveExpired(mode: expiredMode, duration: expiredDuration)
        } else {
            updateRemainingLabel()
        }
    }

    private func updateRemainingLabel() {
        let formatted = endDate.flatMap { Self.remainingLabel(until: $0) }
        if remainingLabel != formatted {
            remainingLabel = formatted
        }
    }

    private static func remainingLabel(until endDate: Date) -> String? {
        let remaining = endDate.timeIntervalSinceNow
        guard remaining > 0 else { return nil }
        let totalMinutes = max(1, Int(ceil(remaining / 60.0)))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m left"
        } else if hours > 0 {
            return "\(hours)h left"
        } else {
            return "\(minutes)m left"
        }
    }

    private func clearTimers() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        if let timerActivity {
            ProcessInfo.processInfo.endActivity(timerActivity)
            self.timerActivity = nil
        }
    }

    private func syncAssertions(for targetMode: KeepAliveMode) -> Bool {
        let reason = "ChargeLimiter Keep Alive" as CFString

        if systemAssertionID == nil {
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            guard result == kIOReturnSuccess else {
                keepAliveLog.error("Failed to create system sleep assertion: \(result, privacy: .public)")
                return false
            }
            systemAssertionID = id
        }

        switch targetMode {
        case .keepScreenOn:
            if displayAssertionID == nil {
                var id = IOPMAssertionID(kIOPMNullAssertionID)
                let result = IOPMAssertionCreateWithName(
                    kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    reason,
                    &id
                )
                guard result == kIOReturnSuccess else {
                    keepAliveLog.error("Failed to create display sleep assertion: \(result, privacy: .public)")
                    if mode == nil { releaseAssertions() }
                    return false
                }
                displayAssertionID = id
            }

        case .preventSleep:
            if let id = displayAssertionID {
                IOPMAssertionRelease(id)
                displayAssertionID = nil
            }
        }
        return true
    }

    private func releaseAssertions() {
        if let id = displayAssertionID {
            IOPMAssertionRelease(id)
            displayAssertionID = nil
        }
        if let id = systemAssertionID {
            IOPMAssertionRelease(id)
            systemAssertionID = nil
        }
    }
}
