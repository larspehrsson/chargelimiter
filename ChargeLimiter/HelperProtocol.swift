import Foundation

@objc(HelperProtocol)
protocol HelperProtocol {
    func setChargingDisabled(_ disabled: NSNumber, withReply reply: @escaping (NSNumber, NSString?) -> Void)
}

