
import Foundation
import IOKit
import IOKit.ps

class BatteryManager {
    private var timer: Timer?

    // Starts a timer that periodically calls the update handler with new battery info.
    func start(updateHandler: @escaping (Double, Bool) -> Void) {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let (level, isCharging) = self.getBatteryStatus()
            DispatchQueue.main.async {
                updateHandler(level, isCharging)
            }
        }
        // Fire immediately on start.
        timer?.fire()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // Fetches the battery status from IOKit.
    public func getBatteryStatus() -> (level: Double, isCharging: Bool) {
        let snapshot = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(snapshot).takeRetainedValue() as Array

        for source in sources {
            if let info = IOPSGetPowerSourceDescription(snapshot, source).takeUnretainedValue() as? [String: Any] {
                // Use the official IOKit keys to read values.
                let currentCapacity = info[kIOPSCurrentCapacityKey as String] as? Int ?? 0
                let maxCapacity = info[kIOPSMaxCapacityKey as String] as? Int ?? 100
                let isCharging = info[kIOPSIsChargingKey as String] as? Bool ?? false

                // Calculate the percentage.
                let level = max(0.0, min(100.0, Double(currentCapacity) / Double(maxCapacity) * 100.0))
                return (level, isCharging)
            }
        }
        // Return a default value if no power source is found.
        return (100.0, false)
    }
}
