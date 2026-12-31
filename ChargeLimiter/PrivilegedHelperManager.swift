import Foundation
import ServiceManagement

class PrivilegedHelperManager {
    static let shared = PrivilegedHelperManager()

    private let helperLabel = "com.lars.ChargeLimiter.PrivilegedHelper"
    private let helperFileName = "com.lars.ChargeLimiter.PrivilegedHelper"
    private let stateKey = "ChargeLimiter.chargingDisabled"
    private var connection: NSXPCConnection?

    // Sets the charge limit by invoking the helper with root privileges.
    // - enabled == true  -> disable charging (stop at threshold)
    // - enabled == false -> enable charging (allow charging)
    func setChargeLimit(enabled: Bool, completion: @escaping (Bool) -> Void) {
        print("setChargeLimit: \(enabled)")

        if enabled {
            installHelperToolIfNeeded { [weak self] ok in
                guard ok, let self = self else {
                    completion(false)
                    return
                }
                self.callHelper(disable: true) { success in
                    if success { UserDefaults.standard.set(true, forKey: self.stateKey) }
                    completion(success)
                }
            }
        } else {
            // Always request enabling charging when user disables the limit.
            // This ensures a visible helper call and guarantees state, even if
            // we didn't previously disable via this app.
            callHelper(disable: false) { [weak self] success in
                if success { UserDefaults.standard.set(false, forKey: self?.stateKey ?? "") }
                completion(success)
            }
        }
    }

    /// macOS 27+: asks the helper to set macOS's own charge limit (30...95%).
    func setNativeChargeLimit(_ percent: Int, completion: @escaping (Bool, String?) -> Void) {
        guard let proxy = helperProxy(onError: { completion(false, $0) }) else {
            completion(false, "No connection to the helper")
            return
        }
        proxy.setNativeChargeLimit(NSNumber(value: percent)) { success, error in
            DispatchQueue.main.async { completion(success.boolValue, error as String?) }
        }
    }

    func setEnergyMode(
        _ mode: EnergyMode, key: String, source: EnergyModeSource,
        completion: @escaping (Bool, String?) -> Void
    ) {
        guard let proxy = helperProxy(onError: { completion(false, $0) }) else {
            completion(false, "No connection to the helper")
            return
        }
        proxy.setEnergyMode(
            key as NSString, value: NSNumber(value: mode.rawValue),
            onBattery: NSNumber(value: source == .battery)
        ) { success, error in
            DispatchQueue.main.async { completion(success.boolValue, error as String?) }
        }
    }

    func setSleepDisabled(_ disabled: Bool, completion: @escaping (Bool, String?) -> Void) {
        guard let proxy = helperProxy(onError: { completion(false, $0) }) else {
            completion(false, "No connection to the helper")
            return
        }
        proxy.setSleepDisabled(NSNumber(value: disabled)) { success, error in
            DispatchQueue.main.async { completion(success.boolValue, error as String?) }
        }
    }

    private func helperProxy(onError: @escaping (String) -> Void) -> HelperProtocol? {
        if connection == nil {
            let conn = NSXPCConnection(machServiceName: helperLabel, options: .privileged)
            conn.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
            conn.invalidationHandler = { [weak self] in self?.connection = nil }
            conn.resume()
            connection = conn
        }
        return connection?.remoteObjectProxyWithErrorHandler { error in
            DispatchQueue.main.async { onError(error.localizedDescription) }
        } as? HelperProtocol
    }

    // Returns whether charging was previously disabled by this app.
    var chargingWasLimited: Bool {
        UserDefaults.standard.bool(forKey: stateKey)
    }

    // Unconditionally request charging to be enabled (used on quit for safety).
    func ensureChargingEnabled(completion: @escaping (Bool) -> Void) {
        callHelper(disable: false, completion: completion)
    }

    var isHelperInstalled: Bool {
        let fileExists = FileManager.default.isExecutableFile(
            atPath: "/Library/PrivilegedHelperTools/\(helperFileName)")
        let plistExists = FileManager.default.fileExists(
            atPath: "/Library/LaunchDaemons/\(helperLabel).plist")
        return fileExists && plistExists
    }

    func installHelper(completion: @escaping (Bool) -> Void) {
        installHelperToolIfNeeded(completion: completion)
    }

    private func installHelperToolIfNeeded(completion: @escaping (Bool) -> Void) {
        print("Checking and installing helper tool if needed...")
        do {
            // Use the modern SMAppService API to register the helper as a system-wide daemon.
            let service = SMAppService.daemon(plistName: "com.lars.ChargeLimiter.PrivilegedHelper.plist")
            // Attempt to register; if it throws, we'll still proceed since it may
            // already be registered or require user approval handled by macOS.
            try service.register()
            print("Helper tool registered successfully (or already registered).")
            completion(true)
        } catch {
            // Non-fatal: proceed even if register throws (often already registered)
            print("Warning: helper register may have failed or be unnecessary: \(error.localizedDescription)")
            completion(true)
        }
    }

    // Resolve possible locations of the helper executable.
    private func resolveHelperPath() -> String? {
        // Preferred: system-installed helper path.
        let systemPath = "/Library/PrivilegedHelperTools/\(helperFileName)"
        if FileManager.default.isExecutableFile(atPath: systemPath) {
            return systemPath
        }
        // Fallback: embedded helper inside app bundle (development only)
        if let embedded = Bundle.main
            .path(
                forResource: helperFileName, ofType: nil,
                inDirectory: "Contents/Library/LaunchServices")
        {
            if FileManager.default.isExecutableFile(atPath: embedded) { return embedded }
        }
        if let altEmbedded = Bundle.main
            .path(forResource: helperFileName, ofType: nil)
        {
            if FileManager.default.isExecutableFile(atPath: altEmbedded) { return altEmbedded }
        }
        return nil
    }

    // Connects to the helper via XPC and asks it to enable/disable charging.
    private func callHelper(disable: Bool, completion: @escaping (Bool) -> Void) {
        print("Calling helper: \(disable)")

        // Reuse connection if possible
        if connection == nil {
            let conn = NSXPCConnection(machServiceName: helperLabel, options: .privileged)
            conn.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
            conn.invalidationHandler = { [weak self] in self?.connection = nil }
            conn.resume()
            connection = conn
        }
        guard let connection else {
            completion(false)
            return
        }
        let proxy =
            connection.remoteObjectProxyWithErrorHandler { error in
                print("XPC error: \(error.localizedDescription)")
                completion(false)
            } as? HelperProtocol
        proxy?.setChargingDisabled(NSNumber(value: disable)) { success, errStr in
            if let errStr { print("Helper error: \(errStr)") }
            completion(success.boolValue)
        }
    }

    /// Removes ChargeLimiter from this Mac: re-enables charging while the helper is still there,
    /// then runs the bundled uninstall.sh as root (macOS asks for an administrator password).
    /// It removes the helper, its LaunchDaemon, the app bundle and the installer receipts.
    func uninstallEverything(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let script = Bundle.main.path(forResource: "uninstall", ofType: "sh") else {
            completion(.failure(UninstallError.scriptMissing))
            return
        }
        let appPath = Bundle.main.bundleURL.path

        ensureChargingEnabled { [weak self] didEnableCharging in
            if !didEnableCharging {
                print("Warning: could not confirm charging was re-enabled before uninstalling.")
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Self.runAsAdministrator(script: script, appPath: appPath)
                DispatchQueue.main.async {
                    if case .success = result {
                        self?.connection?.invalidate()
                        self?.connection = nil
                    }
                    completion(result)
                }
            }
        }
    }

    enum UninstallError: LocalizedError {
        case scriptMissing
        case cancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .scriptMissing: return "The uninstall script is missing from the app."
            case .cancelled: return "Uninstall was cancelled."
            case let .failed(message): return message
            }
        }
    }

    /// Runs the script with `do shell script … with administrator privileges`; the paths are
    /// passed as arguments and quoted by AppleScript, never spliced into the source.
    private static func runAsAdministrator(script: String, appPath: String) -> Result<Void, Error> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script \"CHARGELIMITER_APP=\" & quoted form of item 2 of argv & \" /bin/bash \" & quoted form of item 1 of argv with administrator privileges",
            "-e", "end run",
            script, appPath,
        ]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()
        do {
            try process.run()
        } catch {
            return .failure(error)
        }
        process.waitUntilExit()
        if process.terminationStatus == 0 { return .success(()) }

        let message = String(
            data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // -128: the user cancelled the password prompt.
        if message.contains("(-128)") { return .failure(UninstallError.cancelled) }
        return .failure(UninstallError.failed(message.isEmpty ? "The uninstall script failed." : message))
    }
}
