import Foundation

/// The file-backed `CounterStorage` used by the agent (PROTOCOL.md, "Rolling
/// counters (replay)"). The interface itself lives in WatchProtocol.swift so
/// that file stays self-contained for the Xcode targets that compile it alone.

enum CounterStorageError: Error {
    case badFile
}

/// Two big-endian UInt64s in `rolling-counters.bin` under
/// `KeyStore.storageDirectory()`, created with 0600 permissions.
struct FileCounterStorage: CounterStorage {
    static let fileName = "rolling-counters.bin"
    static let shared = FileCounterStorage()

    private func fileURL() throws -> URL {
        try KeyStore.storageDirectory().appendingPathComponent(Self.fileName)
    }

    private func read() throws -> (send: UInt64, received: UInt64) {
        let url = try fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return (0, 0) }
        let data = try Data(contentsOf: url)
        guard data.count == 16 else { throw CounterStorageError.badFile }
        return (Self.readBE(data, 0), Self.readBE(data, 8))
    }

    private func write(send: UInt64, received: UInt64) throws {
        let url = try fileURL()
        var data = WatchFraming.bigEndian(send, 8)
        data.append(WatchFraming.bigEndian(received, 8))
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func loadSend() throws -> UInt64 { try read().send }
    func loadReceived() throws -> UInt64 { try read().received }
    func saveSend(_ value: UInt64) throws {
        let r = try read().received
        try write(send: value, received: r)
    }
    func saveReceived(_ value: UInt64) throws {
        let s = try read().send
        try write(send: s, received: value)
    }

    private static func readBE(_ data: Data, _ at: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(data[at + i]) }
        return v
    }
}
