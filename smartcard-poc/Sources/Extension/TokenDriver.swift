import CryptoTokenKit
import os

private let log = Logger(subsystem: TokenConstants.logSubsystem, category: "driver")

/// Entry point for the token extension. The class name is referenced from the
/// extension's Info.plist `com.apple.ctk.driver-class` key as
/// `$(PRODUCT_MODULE_NAME).TokenDriver`.
final class TokenDriver: TKTokenDriver, TKTokenDriverDelegate {

    override init() {
        super.init()
        // The driver is its own delegate. The system retains the driver while
        // the extension is loaded, so this weak self-assignment is valid.
        self.delegate = self
        log.info("TokenDriver init (v2)")
    }

    func tokenDriver(_ driver: TKTokenDriver,
                     tokenFor configuration: TKToken.Configuration) throws -> TKToken {
        log.info("tokenDriver(tokenFor:) instanceID=\(configuration.instanceID, privacy: .public)")
        return Token(tokenDriver: driver, instanceID: configuration.instanceID,
                     keyData: configuration.configurationData)
    }

    func tokenDriver(_ driver: TKTokenDriver, terminateToken token: TKToken) {
        log.info("tokenDriver(terminateToken:)")
    }
}
