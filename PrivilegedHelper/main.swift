import Foundation
import OSLog

// Unified logger for the privileged helper
private let logger = Logger(
    subsystem: "com.lars.ChargeLimiter.PrivilegedHelper", category: "helper")

// All SMC I/O is performed via the small C shim (smc_shim.c).

// --- C shim wrappers (authoritative path) ---
private func writeSMCKeyViaShim(key: String, data: [UInt8]) -> kern_return_t {
    logger.debug(
        "Attempting SMC write via shim for key '\(key, privacy: .public)' data: \(String(describing: data), privacy: .public)"
    )
    var kr: kern_return_t = kIOReturnError
    key.withCString { cstr in
        data.withUnsafeBufferPointer { buf in
            kr = smc_write_key(cstr, buf.baseAddress, UInt32(data.count))
        }
    }
    if kr == KERN_SUCCESS {
        logger.debug("Shim write succeeded for key '\(key, privacy: .public)'")
    } else {
        logger.error("Shim write failed for key '\(key, privacy: .public)' kr=\(kr)")
    }
    return kr
}

private func readSMCKeyInfoViaShim(_ key: String) -> (kr: kern_return_t, dataSize: Int) {
    var size: UInt32 = 0
    var kr: kern_return_t = kIOReturnError
    key.withCString { cstr in
        kr = smc_read_key_info_size(cstr, &size)
    }
    return (kr, Int(size))
}

// --- XPC interface ---
@objc(HelperProtocol)
protocol HelperProtocol {
    func setChargingDisabled(
        _ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
    func setNativeChargeLimit(
        _ percent: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
    /// Energy Mode (System Settings › Battery) for battery or adapter power: `pmset -b|-c`
    /// with `powermode` 0...2 or `lowpowermode` 0...1.
    func setEnergyMode(
        _ key: NSString, value: NSNumber, onBattery: NSNumber,
        withReply reply: @escaping (NSNumber, NSString?) -> Void)
    /// System-wide sleep disable, including lid-close sleep (`pmset -a disablesleep 0|1`).
    func setSleepDisabled(
        _ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
}

// --- macOS 27+: macOS's own charge limit ---
// macOS 27 firmware no longer has the SMC charge keys (CHTE, CH0B/CH0C, BCLM). macOS's built-in
// Charge Limit is kept in root's com.apple.smartcharging.topoffprotection preferences; as root we
// write it the way the open-source "chargelimit" app does, then tell macOS to re-read it.
// MCLFeatureState is only ever set to 1 (that project measured problems with 0).
private let topOffProtectionDomain = "/var/root/Library/Preferences/com.apple.smartcharging.topoffprotection"

private func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, error.localizedDescription) }
    process.waitUntilExit()
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (process.terminationStatus, output.trimmingCharacters(in: .whitespacesAndNewlines))
}

private func setNativeLimit(_ percent: Int) -> String? {
    guard (30...95).contains(percent) else { return "Limit \(percent)% is outside 30...95%" }
    let steps: [(String, [String])] = [
        ("/usr/bin/defaults", ["write", topOffProtectionDomain, "MCLFeatureState", "-int", "1"]),
        ("/usr/bin/defaults", ["write", topOffProtectionDomain, "mclLimitValue", "-int", String(percent)]),
        ("/usr/bin/notifyutil", ["-p", "com.apple.smartcharging.defaultschanged"]),
    ]
    for (path, arguments) in steps {
        let result = run(path, arguments)
        if result.status != 0 {
            return "\(path) \(arguments.joined(separator: " ")) failed (\(result.status)): \(result.output)"
        }
    }
    return nil
}

// --- Energy Mode ---
// The same setting as System Settings › Battery › Energy Mode. Only these keys and values are
// accepted, so the helper can't be used to change any other power setting.
private func applyEnergyMode(key: String, value: Int, onBattery: Bool) -> String? {
    let allowed: [String: ClosedRange<Int>] = ["powermode": 0...2, "lowpowermode": 0...1]
    guard let range = allowed[key], range.contains(value) else {
        return "Energy mode \(key) \(value) is not allowed"
    }
    let arguments = [onBattery ? "-b" : "-c", key, String(value)]
    let result = run("/usr/bin/pmset", arguments)
    if result.status != 0 {
        return "pmset \(arguments.joined(separator: " ")) failed (\(result.status)): \(result.output)"
    }
    return nil
}

// --- Prevent Lid Sleep (SleepDisabled) ---
// Disables all system sleep, including closing the lid (`pmset -a disablesleep 0|1`).
private func applySleepDisabled(_ disabled: Bool) -> String? {
    let arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
    let result = run("/usr/bin/pmset", arguments)
    if result.status != 0 {
        return "pmset \(arguments.joined(separator: " ")) failed (\(result.status)): \(result.output)"
    }
    return nil
}

final class Helper: NSObject, HelperProtocol {
    func setSleepDisabled(
        _ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void
    ) {
        let flag = disabled.boolValue
        logger.info("Setting disablesleep to \(flag ? 1 : 0)")
        if let error = applySleepDisabled(flag) {
            logger.error("Setting disablesleep failed: \(error, privacy: .public)")
            reply(0, error as NSString)
        } else {
            reply(1, nil)
        }
    }

    func setEnergyMode(
        _ key: NSString, value: NSNumber, onBattery: NSNumber,
        withReply reply: @escaping (NSNumber, NSString?) -> Void
    ) {
        let source = onBattery.boolValue ? "battery" : "power adapter"
        logger.info("Setting energy mode on \(source, privacy: .public): \(key as String, privacy: .public) \(value.intValue)")
        if let error = applyEnergyMode(
            key: key as String, value: value.intValue, onBattery: onBattery.boolValue)
        {
            logger.error("Setting energy mode failed: \(error, privacy: .public)")
            reply(0, error as NSString)
        } else {
            reply(1, nil)
        }
    }

    func setNativeChargeLimit(
        _ percent: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void
    ) {
        logger.info("Setting macOS charge limit to \(percent.intValue)%")
        if let error = setNativeLimit(percent.intValue) {
            logger.error("Setting macOS charge limit failed: \(error, privacy: .public)")
            reply(0, error as NSString)
        } else {
            reply(1, nil)
        }
    }

    func setChargingDisabled(
        _ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void
    ) {

        if disabled.boolValue == true {
            logger.info("Disabling charging")
        } else {
            logger.info("Enabling charging")
        }

        // logger.debug("Received XPC request setChargingDisabled=\(disabled.boolValue, privacy: .public)")

        // Resolve which SMC keys are available on this machine.
        let (krModern, sizeModern) = readSMCKeyInfoViaShim("CHTE")
        let (krLegacyBCLM, sizeBCLM) = readSMCKeyInfoViaShim("BCLM")
        let (krLegacyBCDS, sizeBCDS) = readSMCKeyInfoViaShim("BCDS")
        logger.debug(
            "Key probe: CHTE kr=\(krModern) size=\(sizeModern), BCLM kr=\(krLegacyBCLM) size=\(sizeBCLM), BCDS kr=\(krLegacyBCDS) size=\(sizeBCDS)"
        )

        var finalKR: kern_return_t = kIOReturnUnsupported

        if krModern == KERN_SUCCESS && sizeModern == 4 {
            // Modern firmware: use CHTE with 4-byte payload
            let enableBytes: [UInt8] = [0x00, 0x00, 0x00, 0x00]
            let disableBytes: [UInt8] = [0x01, 0x00, 0x00, 0x00]
            let bytes = disabled.boolValue ? disableBytes : enableBytes
            logger.debug("Using modern SMC key 'CHTE' size=4")
            finalKR = writeSMCKeyViaShim(key: "CHTE", data: bytes)
        } else if krLegacyBCLM == KERN_SUCCESS && sizeBCLM == 1 && krLegacyBCDS == KERN_SUCCESS
            && sizeBCDS == 1
        {
            // Legacy firmware: write both BCLM and BCDS with 1-byte payloads
            let enableBytes: [UInt8] = [0x00]
            let disableBytes: [UInt8] = [0x02]
            let bytes = disabled.boolValue ? disableBytes : enableBytes
            logger.debug("Using legacy SMC keys 'BCLM'+'BCDS' size=1")
            let kr1 = writeSMCKeyViaShim(key: "BCLM", data: bytes)
            let kr2 = writeSMCKeyViaShim(key: "BCDS", data: bytes)
            finalKR =
                (kr1 == KERN_SUCCESS && kr2 == KERN_SUCCESS)
                ? KERN_SUCCESS : (kr1 != KERN_SUCCESS ? kr1 : kr2)
        } else {
            logger.error("No compatible SMC charging keys found on this system")
            finalKR = kIOReturnUnsupported
        }

        if finalKR == KERN_SUCCESS {
            logger.debug("XPC request succeeded")
            reply(1, nil)
        } else {
            let errorString = "SMC write failed with code \(finalKR)"
            logger.error("XPC request failed: \(errorString, privacy: .public)")
            reply(0, errorString as NSString)
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(
        _ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        logger.debug("Accepting new XPC connection")
        let interface = NSXPCInterface(with: HelperProtocol.self)
        newConnection.exportedInterface = interface
        newConnection.exportedObject = Helper()
        newConnection.resume()
        return true
    }
}

// Entry: if invoked with args, act as CLI; otherwise run XPC daemon.
let args = CommandLine.arguments
if args.count > 1 {
    logger.debug("Running as command-line tool")
    let command = args[1]
    let (krModern, sizeModern) = readSMCKeyInfoViaShim("CHTE")
    let (krLegacyBCLM, sizeBCLM) = readSMCKeyInfoViaShim("BCLM")
    let (krLegacyBCDS, sizeBCDS) = readSMCKeyInfoViaShim("BCDS")
    logger.debug(
        "CLI key probe: CHTE kr=\(krModern) size=\(sizeModern), BCLM kr=\(krLegacyBCLM) size=\(sizeBCLM), BCDS kr=\(krLegacyBCDS) size=\(sizeBCDS)"
    )

    func actionBytes(disable: Bool) -> (key: String, bytes: [UInt8], auxKey: String?)? {
        if krModern == KERN_SUCCESS && sizeModern == 4 {
            let enable: [UInt8] = [0x00, 0x00, 0x00, 0x00]
            let disableB: [UInt8] = [0x01, 0x00, 0x00, 0x00]
            return ("CHTE", disable ? disableB : enable, nil)
        }
        if krLegacyBCLM == KERN_SUCCESS && sizeBCLM == 1 && krLegacyBCDS == KERN_SUCCESS
            && sizeBCDS == 1
        {
            let enable: [UInt8] = [0x00]
            let disableB: [UInt8] = [0x02]
            // We'll write both in the switch below
            return ("BCLM", disable ? disableB : enable, "BCDS")
        }
        return nil
    }

    let disable = (command == "disable")
    guard let plan = actionBytes(disable: disable) else {
        logger.error("No compatible SMC charging keys found for CLI command")
        exit(2)
    }
    var result = writeSMCKeyViaShim(key: plan.key, data: plan.bytes)
    if let aux = plan.auxKey, result == KERN_SUCCESS {
        result = writeSMCKeyViaShim(key: aux, data: plan.bytes)
    }
    exit(result == KERN_SUCCESS ? 0 : 1)
} else {
    let label = "com.lars.ChargeLimiter.PrivilegedHelper"
    logger.debug("Starting XPC listener for \(label, privacy: .public)")
    let listener = NSXPCListener(machServiceName: label)
    let delegate = ListenerDelegate()
    listener.delegate = delegate
    listener.resume()
    // Keep the daemon running.
    RunLoop.current.run()
}
