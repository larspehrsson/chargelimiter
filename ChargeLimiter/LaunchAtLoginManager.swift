import Foundation
import ServiceManagement

/// Opening at login: the app itself as a login item, through `SMAppService`. It is listed in
/// System Settings › General › Login Items, where it can be switched off, and nothing is written
/// to `~/Library/LaunchAgents`.
enum LaunchAtLoginManager {
    private static var service: SMAppService { .mainApp }

    /// On as far as the app goes, including when the user has still to allow it in System Settings.
    static func isEnabled() -> Bool {
        switch service.status {
        case .enabled, .requiresApproval:
            return true
        default:
            return false
        }
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
            if service.status == .requiresApproval {
                // Switched off for this app in System Settings before: only the user can allow it again.
                SMAppService.openSystemSettingsLoginItems()
            }
        } else if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
        }
    }
}
