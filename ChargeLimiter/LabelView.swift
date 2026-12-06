
import SwiftUI
import Foundation
import AppKit

struct LabelView: View {
    // Receive the shared viewModel from the parent.
    @ObservedObject var viewModel: MenuViewModel

    var body: some View {
        HStack(spacing: 4) {
            statusIconImage
            Text(String(format: "%.0f%%", viewModel.batteryLevel))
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

    // Render a single composite NSImage with explicit tint so Menu Bar uses our colors.
    private var statusIconImage: Image {
        Image(nsImage: makeStatusNSImage())
    }

    private func makeStatusNSImage() -> NSImage {
        // Grey when limiter disabled, white when enabled
        let tintNSColor: NSColor = viewModel.isChargeLimitEnabled ? .white : .systemGray
        let tint = Color(nsColor: tintNSColor)

        // Single battery icon (preserves bolt when charging)
        let icon = Image(systemName: batteryIconName)
            .symbolRenderingMode(.monochrome)
            .foregroundColor(tint)
            .frame(width: 18, height: 18)
            .background(Color.clear)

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
