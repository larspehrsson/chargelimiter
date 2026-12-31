import AppKit
import Combine
import Foundation
import OSLog
import UserNotifications

private let notificationLog = Logger(subsystem: "au.pehrsson.ChargeLimiter", category: "notifications")

/// Which notifications ChargeLimiter sends; configured in the menu's "Notifications" submenu.
enum NotificationSettings {
    static let chargeLimitReachedKey = "ChargeLimiter.notifications.chargeLimitReached"
    static let topUpCompleteKey = "ChargeLimiter.notifications.topUpComplete"
    static let keepAliveExpiredKey = "ChargeLimiter.notifications.keepAliveExpired"
    static let playSoundKey = "ChargeLimiter.notifications.playSound"

    static var chargeLimitReached: Bool {
        boolValue(forKey: chargeLimitReachedKey, default: true)
    }

    static var topUpComplete: Bool {
        boolValue(forKey: topUpCompleteKey, default: true)
    }

    static var keepAliveExpired: Bool {
        boolValue(forKey: keepAliveExpiredKey, default: true)
    }

    static var playSound: Bool {
        boolValue(forKey: playSoundKey, default: true)
    }

    static var anyEnabled: Bool {
        chargeLimitReached || topUpComplete || keepAliveExpired
    }

    private static func boolValue(forKey key: String, default defaultValue: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }
}

/// Delivers local macOS notifications for charge limit, top-up, and Keep Alive timer events.
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    var isPermissionDenied: Bool {
        authorizationStatus == .denied
    }

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private override init() {
        super.init()
    }

    func start() {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        refreshAuthorizationStatus { [weak self] status in
            if status == .notDetermined && NotificationSettings.anyEnabled {
                self?.requestAuthorization()
            }
        }
    }

    func refreshAuthorizationStatus(completion: ((UNAuthorizationStatus) -> Void)? = nil) {
        guard isBundledApp else {
            completion?(.notDetermined)
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async {
                self?.authorizationStatus = status
                completion?(status)
            }
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isBundledApp else { return }
        refreshAuthorizationStatus { [weak self] status in
            if status == .notDetermined {
                self?.requestAuthorization()
            }
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func notifyChargeLimitReached(limitPercent: Int) {
        guard NotificationSettings.chargeLimitReached else { return }
        post(
            identifier: "charge-limit-reached",
            title: "Charge Limit Reached",
            body: "Battery reached your \(limitPercent)% charge limit."
        )
    }

    func notifyTopUpComplete(limitPercent: Int, limitReenabled: Bool) {
        guard NotificationSettings.topUpComplete else { return }
        let body = if limitReenabled {
            "Battery reached 100%. Charge limit (\(limitPercent)%) has been re-enabled."
        } else {
            "Battery reached 100%. Your \(limitPercent)% charge limit will resume once you unplug."
        }
        post(
            identifier: "top-up-complete",
            title: "Top Up Complete",
            body: body
        )
    }

    func notifyKeepAliveExpired(mode: KeepAliveMode?, duration: KeepAliveDuration?) {
        guard NotificationSettings.keepAliveExpired else { return }
        let title = if let mode {
            "\(mode.title) Ended"
        } else {
            "Keep Alive Ended"
        }
        let body = if let duration, duration != .indefinitely {
            "Your \(duration.title.lowercased()) timer has finished. Normal sleep settings resumed."
        } else {
            "Your Keep Alive timer has finished. Normal sleep settings resumed."
        }
        post(
            identifier: "keep-alive-expired",
            title: title,
            body: body
        )
    }

    /// Sent whatever the notification settings are: another app did this, not the user.
    func notifyLidSleepPrevented(until endDate: Date) {
        let time = endDate.formatted(date: .omitted, time: .shortened)
        post(
            identifier: "lid-sleep-prevented",
            title: "Prevent Lid Sleep Is On",
            body: "Another app or script turned it on. Your Mac stays awake with the lid closed until \(time)."
        )
    }

    func notifyLidSleepLimitReached() {
        guard NotificationSettings.keepAliveExpired else { return }
        post(
            identifier: "lid-sleep-limit-reached",
            title: "Prevent Lid Sleep Ended",
            body: "The time limit was reached. Normal sleep settings resumed."
        )
    }

    func sendTestNotification() {
        guard isBundledApp else {
            Alerts.inform("Notifications Unavailable", "Notifications require running ChargeLimiter as an app bundle.")
            return
        }
        refreshAuthorizationStatus { [weak self] status in
            guard let self else { return }
            switch status {
            case .authorized, .provisional:
                self.deliver(
                    identifier: "test",
                    title: "ChargeLimiter",
                    body: "Notifications are working."
                ) { error in
                    if let error {
                        Alerts.inform("Notification Failed", error.localizedDescription)
                    }
                }
            case .notDetermined:
                self.requestAuthorization { [weak self] granted, error in
                    if let error {
                        Alerts.inform("Notification Permission Failed", error.localizedDescription)
                    } else if granted {
                        self?.deliver(
                            identifier: "test",
                            title: "ChargeLimiter",
                            body: "Notifications are working."
                        ) { deliverError in
                            if let deliverError {
                                Alerts.inform("Notification Failed", deliverError.localizedDescription)
                            }
                        }
                    } else {
                        Alerts.inform(
                            "Notifications Not Allowed",
                            "Allow notifications for ChargeLimiter in System Settings › Notifications."
                        )
                    }
                }
            case .denied, .ephemeral:
                Alerts.inform(
                    "Notifications Disabled",
                    "Enable notifications for ChargeLimiter in System Settings › Notifications."
                )
            @unknown default:
                break
            }
        }
    }

    private func requestAuthorization(completion: ((Bool, Error?) -> Void)? = nil) {
        guard isBundledApp else {
            completion?(false, nil)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                notificationLog.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            }
            DispatchQueue.main.async {
                self?.refreshAuthorizationStatus()
                completion?(granted, error)
            }
        }
    }

    private func post(identifier: String, title: String, body: String) {
        guard isBundledApp else { return }
        refreshAuthorizationStatus { [weak self] status in
            guard let self else { return }
            switch status {
            case .authorized, .provisional:
                self.deliver(identifier: identifier, title: title, body: body)
            case .notDetermined:
                self.requestAuthorization { [weak self] granted, _ in
                    if granted {
                        self?.deliver(identifier: identifier, title: title, body: body)
                    }
                }
            case .denied, .ephemeral:
                notificationLog.debug("Skipping notification '\(identifier, privacy: .public)' (status: \(status.rawValue, privacy: .public))")
            @unknown default:
                break
            }
        }
    }

    private func deliver(
        identifier: String,
        title: String,
        body: String,
        completion: ((Error?) -> Void)? = nil
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if NotificationSettings.playSound {
            content.sound = .default
        }

        let uniqueID = "\(identifier)-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: uniqueID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                notificationLog.error("Failed to deliver notification '\(identifier, privacy: .public)': \(error.localizedDescription, privacy: .public)")
            } else {
                notificationLog.info("Delivered notification '\(identifier, privacy: .public)'")
            }
            if let completion {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
