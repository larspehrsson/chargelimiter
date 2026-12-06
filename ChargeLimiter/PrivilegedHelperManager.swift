import Foundation
import Security
import ServiceManagement

class PrivilegedHelperManager {
    static let shared = PrivilegedHelperManager()

    private let helperLabel = "com.lars.ChargeLimiter.PrivilegedHelper"
    private let helperFileName = "com.lars.ChargeLimiter.PrivilegedHelper"
    private let stateKey = "ChargeLimiter.chargingDisabled"
    private var connection: NSXPCConnection?

    enum HelperRemovalError: LocalizedError {
        case notInstalled
        case authorizationFailed
        case smcResetFailed
        case underlying(Error)

        var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "The helper is not currently installed."
            case .authorizationFailed:
                return "Authorization was denied."
            case .smcResetFailed:
                return "Failed to re-enable charging before removal."
            case let .underlying(error):
                return error.localizedDescription
            }
        }
    }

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

    func uninstallHelper(completion: @escaping (Result<Void, Error>) -> Void) {
        // Always try to re-enable charging before removing the helper.
        ensureChargingEnabled { [weak self] didEnableCharging in
            guard let self else { return }

            DispatchQueue.global(qos: .userInitiated).async {
                let result: Result<Void, Error>
                if #available(macOS 13.0, *) {
                    let service = SMAppService.daemon(plistName: "com.lars.ChargeLimiter.PrivilegedHelper.plist")
                    switch service.status {
                    case .notRegistered:
                        result = .failure(HelperRemovalError.notInstalled)
                    default:
                        do {
                            try service.unregister()
                            result = .success(())
                        } catch {
                            result = .failure(HelperRemovalError.underlying(error))
                        }
                    }
                } else {
                    var authRef: AuthorizationRef?
                    let flags: AuthorizationFlags = [.extendRights, .interactionAllowed, .preAuthorize]
                    let authStatus = AuthorizationCreate(nil, nil, flags, &authRef)
                    if authStatus != errAuthorizationSuccess {
                        result = .failure(HelperRemovalError.authorizationFailed)
                    } else if let authRef = authRef {
                        var cfError: Unmanaged<CFError>?
                        let ok = SMJobRemove(
                            kSMDomainSystemLaunchd,
                            self.helperLabel as CFString,
                            authRef,
                            true,
                            &cfError
                        )
                        AuthorizationFree(authRef, [])
                        if ok {
                            result = .success(())
                        } else if let cfError {
                            result = .failure(cfError.takeRetainedValue() as Error)
                        } else {
                            result = .failure(HelperRemovalError.underlying(NSError(
                                domain: NSOSStatusErrorDomain,
                                code: Int(errAuthorizationInternal),
                                userInfo: nil
                            )))
                        }
                    } else {
                        result = .failure(HelperRemovalError.authorizationFailed)
                    }
                }

                DispatchQueue.main.async {
                    if case .success = result {
                        if !didEnableCharging {
                            print("Warning: Unable to confirm charging re-enabled before helper removal.")
                        }
                        self.connection?.invalidate()
                        self.connection = nil
                        UserDefaults.standard.set(false, forKey: self.stateKey)
                    }
                    if didEnableCharging {
                        completion(result)
                    } else if case .success = result {
                        completion(.failure(HelperRemovalError.smcResetFailed))
                    } else {
                        completion(result)
                    }
                }
            }
        }
    }
}
