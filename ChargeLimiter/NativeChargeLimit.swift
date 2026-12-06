import Foundation
import IOKit.ps
import OSLog

private let nativeLog = Logger(subsystem: "au.pehrsson.ChargeLimiter", category: "native-limit")

/// macOS 27+: macOS's own Charge Limit (System Settings › Battery › Charging), which ChargeLimiter
/// uses because macOS 27 firmware no longer has the SMC charge keys.
///
/// - Setting a limit (30...95%) is done as root by the helper (`setNativeChargeLimit`).
/// - Switching it off is PowerUI's `disableMCL:`, from the user's session, as macOS itself does.
/// - The firmware enforces the limit even while ChargeLimiter isn't running, and across reboots.
///
/// The mechanism follows the open-source "chargelimit" app (github.com/chargelimit/chargelimit).
enum NativeChargeLimit {
    /// True on macOS 27 and later, where the SMC charge keys are gone.
    static var isActive: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    /// Remembered so ChargeLimiter only ever switches off a limit it set itself, never one the
    /// user chose in System Settings.
    private static let setByAppKey = "ChargeLimiter.nativeLimitSetByApp"
    static var limitWasSetByApp: Bool {
        get { UserDefaults.standard.bool(forKey: setByAppKey) }
        set { UserDefaults.standard.set(newValue, forKey: setByAppKey) }
    }

    // MARK: Switching off (PowerUI)

    private static let powerUIPath = "/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI"

    /// Removes the limit (lets the battery charge to 100%). Calls back on the main queue.
    static func disable(completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = callDisableMCL()
            DispatchQueue.main.async {
                if ok { limitWasSetByApp = false }
                completion(ok)
            }
        }
    }

    private static func callDisableMCL() -> Bool {
        guard dlopen(powerUIPath, RTLD_NOW) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type
        else {
            nativeLog.error("PowerUISmartChargeClient is not available")
            return false
        }
        let initSel = NSSelectorFromString("initWithClientName:")
        let disableSel = NSSelectorFromString("disableMCL:")
        guard cls.instancesRespond(to: initSel), cls.instancesRespond(to: disableSel),
              let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let initIMP = class_getMethodImplementation(cls, initSel),
              let disableIMP = class_getMethodImplementation(cls, disableSel)
        else {
            nativeLog.error("PowerUISmartChargeClient lacks initWithClientName: or disableMCL:")
            return false
        }

        typealias InitFn = @convention(c) (AnyObject, Selector, NSString) -> AnyObject?
        typealias BoolErrFn = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>) -> Bool
        let initialize = unsafeBitCast(initIMP, to: InitFn.self)
        let disableMCL = unsafeBitCast(disableIMP, to: BoolErrFn.self)

        guard let client = initialize(allocated, initSel, "ChargeLimiter" as NSString) else {
            nativeLog.error("initWithClientName: returned nil")
            return false
        }
        // Kept alive for good: the ownership of a client made this way isn't documented, and
        // releasing it too often would crash. It's one small object per call.
        _ = Unmanaged.passRetained(client)

        var error: NSError?
        let ok = disableMCL(client, disableSel, &error)
        if ok {
            nativeLog.info("Charge limit switched off (disableMCL:)")
        } else {
            nativeLog.error("disableMCL: failed: \(error?.localizedDescription ?? "no error", privacy: .public)")
        }
        return ok
    }

    // MARK: Reading back

    /// True while the Mac runs from the power adapter.
    static var isOnAdapterPower: Bool {
        let source = IOPSGetProvidingPowerSourceType(IOPSCopyPowerSourcesInfo()?.takeRetainedValue())?
            .takeUnretainedValue() as String?
        return source == kIOPMACPowerKey
    }

    /// The limit macOS reports, from `pmset -g battlimit`: 100 when there's none, nil when it
    /// can't tell. Only meaningful on adapter power (on battery, macOS reports no limit after a
    /// few minutes even though it's kept). Limits macOS sets itself for Optimized Battery
    /// Charging are ignored.
    static func currentLimit() -> Int? {
        guard isOnAdapterPower else { return nil }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "battlimit"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return parseBattlimit(text)
    }

    static func parseBattlimit(_ text: String) -> Int? {
        if text.contains("No battery level limits set") { return 100 }
        var values = Set<Int>()
        var sawOptimizedOnly = false
        for entry in text.components(separatedBy: "}") {
            guard let range = entry.range(of: #"chargeSocLimitSoc = (\d+);"#, options: .regularExpression)
            else { continue }
            if entry.contains("chargeSocLimitReason = optimizedBatteryCharging;") {
                sawOptimizedOnly = true
                continue
            }
            let digits = entry[range].filter(\.isNumber)
            if let value = Int(digits) { values.insert(value) }
        }
        if values.count == 1 { return values.first }
        if values.isEmpty && sawOptimizedOnly { return 100 }
        return nil
    }
}
