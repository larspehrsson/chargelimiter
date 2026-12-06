import AppKit
import Combine
import OSLog
import Sparkle

private let updateLog = Logger(subsystem: "au.pehrsson.ChargeLimiter", category: "updates")

/// In-app updates via Sparkle. The feed (SUFeedURL) and the public key that updates must be
/// signed with (SUPublicEDKey) are in Support/ChargeLimiter-Info.plist; the CI build publishes
/// appcast.xml on the GitHub "latest" release.
///
/// An update is the installer pkg (app + privileged helper together, so they never disagree
/// about the XPC protocol), which macOS asks an administrator to authorize.
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()

    @Published private(set) var canCheckForUpdates = false

    private var controller: SPUStandardUpdaterController!
    private var cancellable: AnyCancellable?

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        cancellable = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
    }

    var updater: SPUUpdater { controller.updater }

    var automaticallyChecksForUpdates: Bool {
        get { updater.automaticallyChecksForUpdates }
        set {
            objectWillChange.send()
            updater.automaticallyChecksForUpdates = newValue
        }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    // A menu bar app has no Dock icon or main window: let Sparkle show scheduled update
    // alerts gently instead of popping them over whatever the user is doing.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    // MARK: Logging (log stream --predicate 'subsystem == "au.pehrsson.ChargeLimiter"')

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        updateLog.info("Found update \(item.displayVersionString, privacy: .public) (\(item.versionString, privacy: .public))")
    }

    /// The update is unpacked: for the installer pkg this comes right after the administrator
    /// password prompt, which hands focus back to whichever app was frontmost. A menu bar app is
    /// never frontmost by itself (and isn't in Command-Tab), so without this the "Install and
    /// Relaunch" window Sparkle shows next is left behind the other apps' windows.
    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        updateLog.info("Extracted update \(item.displayVersionString, privacy: .public); bringing the install window forward")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.activate()
            for window in NSApp.windows where window.isVisible && window.canBecomeKey {
                window.orderFrontRegardless()
            }
        }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        updateLog.info("Will install update \(item.displayVersionString, privacy: .public)")
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        updateLog.info("Asked whether to relaunch after the update: yes")
        return true
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        updateLog.info("Will relaunch after the update")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // "You're up to date" also arrives here; it isn't a failure.
        if (error as NSError).code == Int(SUError.noUpdateError.rawValue) {
            updateLog.info("No update available")
        } else {
            updateLog.error("Update aborted: \(error.localizedDescription, privacy: .public)")
        }
    }
}
