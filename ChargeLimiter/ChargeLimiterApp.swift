
import SwiftUI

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
        // Start Sparkle now, so scheduled update checks run without the menu being opened.
        _ = AppUpdater.shared
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        // This is a crucial step.
        // Always re-enable charging when the app quits.
        print("Application is quitting. Re-enabling charging.")
        PrivilegedHelperManager.shared.ensureChargingEnabled { success in
            if !success {
                print("Error: Failed to re-enable charging on quit.")
            }
        }
        // Note: This is a synchronous call in this example for simplicity,
        // but be aware it might not complete if the app terminates too quickly.
    }
}
