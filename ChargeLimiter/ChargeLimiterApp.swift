
import OSLog
import SwiftUI

let lifecycleLog = Logger(subsystem: "au.pehrsson.ChargeLimiter", category: "lifecycle")

@main
struct ChargeLimiterApp: App {
    // Create the single source of truth for the view model.
    @StateObject private var viewModel = MenuViewModel()
    
    // Use a delegate to handle app lifecycle events, like quitting.
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // MenuBarExtra is the scene for creating menu bar apps.
        MenuBarExtra {
            // Pass the shared view model to the menu content.
            MenuView(viewModel: viewModel)
        } label: {
            // Pass the shared view model to the menu bar icon.
            LabelView(viewModel: viewModel)
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        lifecycleLog.info("Launched, version \(version, privacy: .public), pid \(ProcessInfo.processInfo.processIdentifier)")
        // Start Sparkle now, so scheduled update checks run without the menu being opened.
        _ = AppUpdater.shared
        _ = KeepAliveManager.shared
        StatusItemRightClickMonitor.shared.start()
        NotificationManager.shared.start()
    }

    /// `chargelimiter://` URLs, also when opening one is what launched the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { URLCommand.handle(url) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Also reached by the quit Apple event Sparkle sends after installing an update.
        let event = NSAppleEventManager.shared().currentAppleEvent
        lifecycleLog.info("Quit requested (Apple event: \(event != nil, privacy: .public))")
        guard KeepAliveManager.shared.needsSleepRestoreOnQuit else {
            KeepAliveManager.shared.restoreForTermination()
            return .terminateNow
        }
        var replied = false
        let finish = {
            guard !replied else { return }
            replied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            finish()
        }
        KeepAliveManager.shared.restoreForTermination {
            finish()
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        lifecycleLog.info("Terminating")
        KeepAliveManager.shared.restoreForTermination {}
        // This is a crucial step.
        // Always re-enable charging when the app quits.
        print("Application is quitting. Re-enabling charging.")
        // macOS 27+: macOS's own limit stays in force after quitting (that's the point of it);
        // there are no SMC keys to reset.
        if NativeChargeLimit.isActive { return }
        PrivilegedHelperManager.shared.ensureChargingEnabled { success in
            if !success {
                print("Error: Failed to re-enable charging on quit.")
            }
        }
        // Note: This is a synchronous call in this example for simplicity,
        // but be aware it might not complete if the app terminates too quickly.
    }
}
