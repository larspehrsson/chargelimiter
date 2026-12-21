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

/// Manages IOKit idle-sleep and display-sleep assertions, either indefinitely or for a preset
/// duration. Assertions live in user space and are automatically reclaimed by macOS if the app
/// exits unexpectedly.
final class KeepAliveManager: ObservableObject {
    static let shared = KeepAliveManager()

    private static let lastModeKey = "ChargeLimiter.keepAlive.lastMode"

    @Published private(set) var mode: KeepAliveMode?
    @Published private(set) var activeDuration: KeepAliveDuration?
    @Published private(set) var remainingLabel: String?

    var isEnabled: Bool { mode != nil }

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
            }
        }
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
        guard let endDate else {
            remainingLabel = nil
            return
        }
        let remaining = endDate.timeIntervalSinceNow
        guard remaining > 0 else {
            remainingLabel = nil
            return
        }
        let totalMinutes = max(1, Int(ceil(remaining / 60.0)))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        let formatted: String
        if hours > 0 && minutes > 0 {
            formatted = "\(hours)h \(minutes)m left"
        } else if hours > 0 {
            formatted = "\(hours)h left"
        } else {
            formatted = "\(minutes)m left"
        }
        if remainingLabel != formatted {
            remainingLabel = formatted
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
