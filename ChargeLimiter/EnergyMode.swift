import Foundation

/// Energy Mode, as in System Settings › Battery: macOS keeps one for battery power and one for
/// the power adapter. Read with `pmset` (no privileges needed); set by the helper, as root.
enum EnergyMode: Int, CaseIterable, Identifiable {
    case automatic = 0, low = 1, high = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .low: "Low Power"
        case .high: "High Power"
        }
    }
}

enum EnergyModeSource: CaseIterable, Identifiable {
    case battery, adapter

    var id: Self { self }

    var title: String {
        switch self {
        case .battery: "On Battery"
        case .adapter: "On Power Adapter"
        }
    }

    /// The heading of this source's section in `pmset -g custom`.
    fileprivate var pmsetHeading: String {
        switch self {
        case .battery: "Battery Power:"
        case .adapter: "AC Power:"
        }
    }
}

struct EnergyModeSettings: Equatable {
    /// The modes this Mac offers: Automatic and Low Power everywhere, High Power only on some
    /// models.
    var supported: [EnergyMode]
    var battery: EnergyMode?
    var adapter: EnergyMode?
    /// The `pmset` setting that holds the mode: `powermode` (0/1/2), or on Macs without High
    /// Power Mode possibly the older `lowpowermode` (0/1).
    var key: String

    func mode(for source: EnergyModeSource) -> EnergyMode? {
        source == .battery ? battery : adapter
    }

    /// Reads the current settings, or nil if this Mac has no Energy Mode.
    static func read() -> EnergyModeSettings? {
        let capabilities = pmset(["-g", "cap"]).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard capabilities.contains("lowpowermode") else { return nil }
        var supported: [EnergyMode] = [.automatic, .low]
        if capabilities.contains("highpowermode") { supported.append(.high) }

        let custom = pmset(["-g", "custom"])
        let key = custom.contains(" powermode ") ? "powermode" : "lowpowermode"
        var settings = EnergyModeSettings(supported: supported, key: key)
        var source: EnergyModeSource?
        for line in custom.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let heading = EnergyModeSource.allCases.first(where: { $0.pmsetHeading == text }) {
                source = heading
                continue
            }
            let fields = text.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 2, fields[0] == key, let value = Int(fields[1]),
                  let mode = EnergyMode(rawValue: value)
            else { continue }
            switch source {
            case .battery: settings.battery = mode
            case .adapter: settings.adapter = mode
            case nil: break
            }
        }
        return settings
    }

    private init(supported: [EnergyMode], key: String) {
        self.supported = supported
        self.key = key
    }

    private static func pmset(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
