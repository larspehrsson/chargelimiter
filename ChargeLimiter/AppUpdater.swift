import Combine
import Sparkle

/// In-app updates via Sparkle. The feed (SUFeedURL) and the public key that updates must be
/// signed with (SUPublicEDKey) are in Support/ChargeLimiter-Info.plist; the CI build publishes
/// appcast.xml on the GitHub "latest" release.
///
/// An update is the installer pkg (app + privileged helper together, so they never disagree
/// about the XPC protocol), which macOS asks an administrator to authorize.
final class AppUpdater: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()

    @Published private(set) var canCheckForUpdates = false

    private var controller: SPUStandardUpdaterController!
    private var cancellable: AnyCancellable?

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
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
}
