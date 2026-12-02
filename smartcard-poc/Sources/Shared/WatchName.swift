import Foundation

/// The watch's user-visible name, sent after the 32-byte commitment in the
/// PAIR_HELLO reply (PROTOCOL.md, "Also in v3"). It is public data, stored in
/// `KeyStore.storageDirectory()`; it is never logged.
enum WatchName {
    static let fileName = "watch-name.txt"

    /// Drops a trailing Bluetooth suffix of the form " (XXXX)" (four hex digits).
    static func strippingBluetoothSuffix(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.lastIndex(of: "("),
              open < name.index(before: name.endIndex) else { return name }
        let inside = String(name[name.index(after: open)..<name.index(before: name.endIndex)])
        guard inside.count == 4, inside.allSatisfy({ $0.isHexDigit }) else { return name }
        return String(name[..<open]).trimmingCharacters(in: .whitespaces)
    }

    static func store(_ name: String) throws {
        let url = try KeyStore.storageDirectory().appendingPathComponent(fileName)
        try name.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func load() -> String? {
        guard let url = try? KeyStore.storageDirectory().appendingPathComponent(fileName),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return s
    }

    static func forget() {
        guard let url = try? KeyStore.storageDirectory().appendingPathComponent(fileName) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
