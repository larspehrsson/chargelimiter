import Foundation

@objc(HelperProtocol)
protocol HelperProtocol {
    func setChargingDisabled(_ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
    /// macOS 27+: sets macOS's own charge limit (30...95%), which the SMC keys can no longer do.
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

