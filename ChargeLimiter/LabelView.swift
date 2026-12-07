import AppKit
import SwiftUI

/// How the menu bar item looks; set in the menu's "Menu Bar Icon" submenu.
enum MenuBarIconSettings {
    static let showIconKey = "ChargeLimiter.menuBar.showIcon"
    static let showPercentageKey = "ChargeLimiter.menuBar.showPercentage"
    static let verticalKey = "ChargeLimiter.menuBar.verticalBattery"
}

struct LabelView: View {
    // Receive the shared viewModel from the parent.
    @ObservedObject var viewModel: MenuViewModel

    @AppStorage(MenuBarIconSettings.showIconKey) private var showIcon = true
    @AppStorage(MenuBarIconSettings.showPercentageKey) private var showPercentage = true
    @AppStorage(MenuBarIconSettings.verticalKey) private var verticalBattery = false

    var body: some View {
        HStack(spacing: 4) {
            // The menu can't hide both, but fall back to the icon if the settings say so anyway.
            if showIcon || !showPercentage {
                Image(nsImage: makeStatusNSImage())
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
    private func makeStatusNSImage() -> NSImage {
        // Grey when limiter disabled, white when enabled
        let tintNSColor: NSColor = viewModel.isChargeLimitEnabled ? .white : .systemGray
        let tint = Color(nsColor: tintNSColor)

        let icon: AnyView
        if verticalBattery {
            icon = AnyView(
                VerticalBattery(level: viewModel.batteryLevel, charging: viewModel.isCharging, tint: tint)
                    .frame(width: 10, height: 18))
        } else {
            // Single battery icon (preserves bolt when charging)
            icon = AnyView(
                Image(systemName: batteryIconName)
                    .symbolRenderingMode(.monochrome)
                    .foregroundColor(tint)
                    .frame(width: 18, height: 18))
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
