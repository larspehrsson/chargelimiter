import Foundation

@objc(HelperProtocol)
protocol HelperProtocol {
    func setChargingDisabled(_ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
    /// macOS 27+: sets macOS's own charge limit (30...95%), which the SMC keys can no longer do.
    func setNativeChargeLimit(
        _ percent: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
}

