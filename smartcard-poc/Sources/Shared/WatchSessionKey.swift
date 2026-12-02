import Foundation
import CryptoKit
import Security

/// The Mac half of the paired BLE channel: K_m2w ‖ K_w2m, 64 bytes
/// (protocol v4). Requests are sealed with K_m2w, replies opened with K_w2m.
/// K_mac is derived during pairing for the PAIR_FINISH confirmation only and
/// is never stored.
///
/// Stored as a generic password in the user's login keychain, created by the
/// Agent binary (`WatchUnlockAgent --pair`), so the item's ACL trusts the
/// Agent's stable code signature ("WatchUnlock Local Signing"). Never written to
/// a file, never logged. Any stored length other than 64 means "not paired":
/// there is deliberately no migration from the v3 single key.
///
/// The Agent also caches the keys in memory once loaded, so requests keep
/// working if the login keychain happens to be locked while the screen is.
enum WatchSessionKey {
    private static let service = "io.github.marcoslor.watchunlock.session-key"
    private static let account = "watch"

    /// Whether a pairing is stored, from the item's attributes only. Reading
    /// attributes never shows a keychain prompt; reading the data does, for
    /// every binary the item's ACL doesn't list, and again after each rebuild
    /// of a self-signed one. The app uses this; only the agent reads the keys
    /// (R-KEY-3). (2026-12-02: the app's refresh read the data and prompted for
    /// the login password dozens of times after a rebuild.)
    static func isStored() -> Bool {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
    }

    static func load() -> WatchChannelKeys? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return WatchChannelKeys(storedData: data)
    }

    @discardableResult
    static func store(_ keys: WatchChannelKeys) -> OSStatus {
        delete()
        let data = keys.storedData
        var attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "WatchUnlock paired watch channel keys",
            kSecValueData as String: data,
        ]
        if let access = buildSharedAccess() {
            attrs[kSecAttrAccess as String] = access
        }
        return SecItemAdd(attrs as CFDictionary, nil)
    }

    /// Trust both the creating app and the bundled WatchUnlockAgent so the agent
    /// can read channel keys without a keychain ACL prompt (macOS login keychain).
    private static func buildSharedAccess() -> SecAccess? {
        var trusted: [SecTrustedApplication] = []
        var selfApp: SecTrustedApplication?
        if SecTrustedApplicationCreateFromPath(nil, &selfApp) == errSecSuccess, let selfApp {
            trusted.append(selfApp)
        }
        let agentPath = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/WatchUnlockAgent.app")
            .path
        if FileManager.default.fileExists(atPath: agentPath) {
            var agentApp: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(agentPath, &agentApp) == errSecSuccess, let agentApp {
                trusted.append(agentApp)
            }
        }
        guard !trusted.isEmpty else { return nil }
        var access: SecAccess?
        guard SecAccessCreate("WatchUnlock paired watch channel keys" as CFString, trusted as CFArray, &access) == errSecSuccess else {
            return nil
        }
        return access
    }

    static func delete() {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
