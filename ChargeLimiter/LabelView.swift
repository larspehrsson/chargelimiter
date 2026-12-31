import AppKit
import SwiftUI

/// How the menu bar item looks and behaves; set in the menu's "Menu Bar Icon" submenu.
enum MenuBarIconSettings {
    static let showIconKey = "ChargeLimiter.menuBar.showIcon"
    static let showPercentageKey = "ChargeLimiter.menuBar.showPercentage"
    static let verticalKey = "ChargeLimiter.menuBar.verticalBattery"
    static let keepAliveIconKey = "ChargeLimiter.menuBar.keepAliveIcon"
    static let rightClickActionKey = "ChargeLimiter.menuBar.rightClickAction"

    static var rightClickAction: MenuBarRightClickAction {
        guard let raw = UserDefaults.standard.string(forKey: rightClickActionKey),
              let action = MenuBarRightClickAction(rawValue: raw)
        else { return .openMenu }
        return action
    }
}

/// What right-clicking (or Control-clicking) the menu bar item does.
enum MenuBarRightClickAction: String, CaseIterable, Identifiable {
    case openMenu
    case togglePreventSleep
    case toggleKeepScreenOn
    case togglePreventLidSleep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openMenu: "Open Menu"
        case .togglePreventSleep: "Toggle Prevent Sleep"
        case .toggleKeepScreenOn: "Toggle Keep Screen On"
        case .togglePreventLidSleep: "Toggle Prevent Lid Sleep"
        }
    }
}

/// Intercepts secondary clicks on the `MenuBarExtra` status item when configured to toggle a
/// Keep Alive mode instead of opening the menu.
final class StatusItemRightClickMonitor {
    static let shared = StatusItemRightClickMonitor()

    private var monitor: Any?
    private var swallowedRightClick = false
    private var swallowedControlClick = false

    private init() {}

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.rightMouseDown, .rightMouseUp, .leftMouseDown, .leftMouseUp]
        ) { [weak self] event in
            let type = event.type
            let windowLevel = event.window?.level
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let swallow = MainActor.assumeIsolated {
                self?.shouldSwallow(type: type, windowLevel: windowLevel, modifiers: modifiers) ?? false
            }
            return swallow ? nil : event
        }
    }

    func shouldSwallow(
        type: NSEvent.EventType,
        windowLevel: NSWindow.Level?,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        if type == .rightMouseUp && swallowedRightClick {
            swallowedRightClick = false
            return true
        }
        if type == .leftMouseUp && swallowedControlClick {
            swallowedControlClick = false
            return true
        }

        guard windowLevel == .statusBar else { return false }

        let action = MenuBarIconSettings.rightClickAction
        guard action != .openMenu else { return false }

        switch type {
        case .rightMouseDown:
            swallowedRightClick = true
            perform(action)
            return true

        case .leftMouseDown where modifiers == .control:
            swallowedControlClick = true
            perform(action)
            return true

        default:
            return false
        }
    }

    private func perform(_ action: MenuBarRightClickAction) {
        switch action {
        case .openMenu:
            break
        case .togglePreventSleep:
            KeepAliveManager.shared.toggleMode(.preventSleep)
        case .toggleKeepScreenOn:
            KeepAliveManager.shared.toggleMode(.keepScreenOn)
        case .togglePreventLidSleep:
            KeepAliveManager.shared.togglePreventLidSleep()
        }
    }
}

struct LabelView: View {
    // Receive the shared viewModel from the parent.
    @ObservedObject var viewModel: MenuViewModel
    @ObservedObject private var keepAlive = KeepAliveManager.shared

    @AppStorage(MenuBarIconSettings.showIconKey) private var showIcon = true
    @AppStorage(MenuBarIconSettings.showPercentageKey) private var showPercentage = true
    @AppStorage(MenuBarIconSettings.verticalKey) private var verticalBattery = false
    @AppStorage(MenuBarIconSettings.keepAliveIconKey) private var keepAliveIcon: KeepAliveIcon = .coffee

    var body: some View {
        let showBattery = showIcon || !showPercentage
        let showKeepAlive = keepAlive.isEnabled
        let showLidAwake = keepAlive.isPreventingLidSleep
        HStack(spacing: 4) {
            // The menu can't hide both battery and percentage; active sleep overrides add their icons.
            if showBattery || showKeepAlive || showLidAwake {
                Image(nsImage: makeStatusNSImage(
                    showBattery: showBattery,
                    showKeepAlive: showKeepAlive,
                    showLidAwake: showLidAwake
                ))
            }
            if showPercentage {
                Text(String(format: "%.0f%%", viewModel.batteryLevel))
            }
        }
    }

    // A computed property to select the correct battery icon.
    private var batteryIconName: String {
        if viewModel.isCharging {
            return "battery.100.bolt"
        }
        switch viewModel.batteryLevel {
        case 95...100:
            return "battery.100"
        case 25..<95:
            return "battery.75"
        case 10..<25:
            return "battery.25"
        case 0..<10:
            return "battery.0"
        default:
            return "battery.100"
        }
    }

    // Render a single NSImage with an explicit tint, so the menu bar uses our colors.
    private func makeStatusNSImage(showBattery: Bool, showKeepAlive: Bool, showLidAwake: Bool) -> NSImage {
        // Grey when limiter disabled, white when enabled; Keep Alive icon is white, and Prevent Lid
        // Sleep adds a red lightning bolt to warn that power is consumed continuously.
        let batteryTint = Color(nsColor: viewModel.isChargeLimitEnabled ? .white : .systemGray)
        let keepAliveTint = Color(nsColor: .white)

        let icon = HStack(spacing: 4) {
            if showLidAwake {
                Image(systemName: "bolt.fill")
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .frame(minWidth: 13, minHeight: 18)
            }
            if showKeepAlive {
                Image(systemName: keepAliveIcon.symbolName)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: keepAliveIcon.menuBarFontSize, weight: .medium))
                    .foregroundStyle(keepAliveTint)
                    .frame(minWidth: 15, minHeight: 18)
            }
            if showBattery {
                if verticalBattery {
                    VerticalBattery(level: viewModel.batteryLevel, charging: viewModel.isCharging, tint: batteryTint)
                        .frame(width: 10, height: 18)
                } else {
                    // Single battery icon (preserves bolt when charging)
                    Image(systemName: batteryIconName)
                        .symbolRenderingMode(.monochrome)
                        .foregroundColor(batteryTint)
                        .frame(width: 18, height: 18)
                }
            }
        }

        let renderer = ImageRenderer(content: icon)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        if let img = renderer.nsImage {
            img.isTemplate = false // ensure Menu Bar does not retint it
            return img
        }
        // Fallback tiny image to avoid crashes
        let fallback = NSImage(size: NSSize(width: 18, height: 18))
        fallback.isTemplate = false
        return fallback
    }
}

/// An upright battery: a terminal on top and a fill that follows the level. While charging it
/// shows a bolt instead of the fill, like the horizontal symbol does.
private struct VerticalBattery: View {
    let level: Double
    let charging: Bool
    let tint: Color

    var body: some View {
        VStack(spacing: 1) {
            RoundedRectangle(cornerRadius: 0.75)
                .fill(tint)
                .frame(width: 4, height: 1.5)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2.5)
                    .strokeBorder(tint, lineWidth: 1.2)
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(tint)
                        .frame(maxHeight: .infinity)
                } else {
                    GeometryReader { geometry in
                        let inner = geometry.size.height - 4
                        RoundedRectangle(cornerRadius: 1)
                            .fill(tint)
                            .frame(height: max(1, inner * min(100, max(0, level)) / 100))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(2)
                    }
                }
            }
        }
    }
}
