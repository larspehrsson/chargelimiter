import Foundation
import OSLog

private let urlLog = Logger(subsystem: "au.pehrsson.ChargeLimiter", category: "url")

/// What scripts and AI agents can ask for by opening a URL:
/// - `chargelimiter://prevent-lid-sleep?state=on[&minutes=1...1440]`
/// - `chargelimiter://prevent-lid-sleep?state=off`
///
/// Any app can open these URLs, so turning it on always has a time limit and shows a notification.
enum URLCommand: Equatable {
    case preventLidSleep(minutes: Int)
    case allowLidSleep

    static let defaultMinutes = 120
    static let allowedMinutes = 1...1440

    /// Nil if anything in the URL isn't understood, so a typo never turns into a default.
    init?(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.host == "prevent-lid-sleep", ["", "/"].contains(components.path)
        else { return nil }

        var state: String?
        var minutes: Int?
        for item in components.queryItems ?? [] {
            switch item.name {
            case "state" where state == nil:
                state = item.value
            case "minutes" where minutes == nil:
                guard let value = item.value.flatMap({ Int($0) }), Self.allowedMinutes.contains(value)
                else { return nil }
                minutes = value
            default:
                return nil
            }
        }

        switch (state, minutes) {
        case ("on", _): self = .preventLidSleep(minutes: minutes ?? Self.defaultMinutes)
        case ("off", nil): self = .allowLidSleep
        default: return nil
        }
    }

    static func handle(_ url: URL) {
        guard let command = URLCommand(url) else {
            urlLog.error("Ignored URL that isn't a valid command: \(url.absoluteString, privacy: .public)")
            return
        }
        urlLog.info("Running URL command: \(url.absoluteString, privacy: .public)")
        switch command {
        case let .preventLidSleep(minutes): KeepAliveManager.shared.preventLidSleep(forMinutes: minutes)
        case .allowLidSleep: KeepAliveManager.shared.setPreventLidSleep(false)
        }
    }
}
