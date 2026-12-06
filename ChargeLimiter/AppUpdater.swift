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
        updateLog.error("Update aborted: \(error.localizedDescription, privacy: .public)")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if let error {
            updateLog.info("Update cycle finished: \(error.localizedDescription, privacy: .public)")
        }
    }
}
