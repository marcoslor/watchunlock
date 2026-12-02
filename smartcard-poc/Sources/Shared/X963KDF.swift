import Foundation
import CommonCrypto

/// ANSI X9.63 key derivation function (SEC1 §3.6.1 / NIST SP 800-56C single-step
/// KDF), the KDF behind SecKeyCopyKeyExchangeResult's
/// `.ecdhKeyExchangeStandardX963SHA256/384/512` (and `.Cofactor…`) algorithms.
///
/// Android's `KeyAgreement` returns only the raw ECDH shared secret `Z` (the
/// x-coordinate of the shared point, 32 bytes for P-256). macOS applies the KDF
/// itself, so the Agent must run this over the watch's raw secret to reproduce
/// the bytes the token extension would otherwise return from a local key.
///
/// KDF(Z, keydatalen, SharedInfo):
///   counter := 1
///   output  := ε
///   repeat: output ||= Hash(Z || I2OSP(counter,4) || SharedInfo); counter++
///   return output[0 .. keydatalen]
enum X963KDF {

    enum Hash {
        case sha256, sha384, sha512

        var digestLength: Int {
            switch self {
            case .sha256: return 32
            case .sha384: return 48
            case .sha512: return 64
            }
        }

        func digest(_ data: Data) -> Data {
            var out = [UInt8](repeating: 0, count: digestLength)
            let bytes = [UInt8](data)
            switch self {
            case .sha256: CC_SHA256(bytes, CC_LONG(bytes.count), &out)
            case .sha384: CC_SHA384(bytes, CC_LONG(bytes.count), &out)
            case .sha512: CC_SHA512(bytes, CC_LONG(bytes.count), &out)
            }
            return Data(out)
        }
    }

    /// Derives `outputSize` bytes from the raw shared secret `Z`.
    /// `sharedInfo` is optional; when present it is appended after the 4-byte
    /// big-endian counter (X9.63 "OtherInfo").
    static func derive(secret Z: Data, sharedInfo: Data?, outputSize: Int, hash: Hash) -> Data {
        guard outputSize > 0 else { return Data() }
        var counter: UInt32 = 1
        var output = Data()
        while output.count < outputSize {
            var input = Data()
            input.append(Z)
            input.append(counterBytes(counter))
            if let sharedInfo { input.append(sharedInfo) }
            output.append(hash.digest(input))
            counter += 1
        }
        return output.prefix(outputSize)
    }

    private static func counterBytes(_ n: UInt32) -> Data {
        var v = n.bigEndian
        return Data(bytes: &v, count: 4)
    }
}
