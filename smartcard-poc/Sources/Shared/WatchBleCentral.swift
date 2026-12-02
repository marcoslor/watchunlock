import Foundation
import CoreBluetooth
import os

/// CoreBluetooth central that talks to the WatchUnlock GATT server
/// (write-then-read request/response model — no notifications/indications).
///
/// Owned by the Agent (LaunchAgent) in the product. For R3 this class is also
/// linked into a standalone `BleProbe` CLI so the BLE round-trip can be measured
/// and the TCC / Bluetooth-permission behaviour of the Agent bundle can be
/// exercised directly.
///
/// The synchronous methods below bridge CoreBluetooth's callback API with a
/// semaphore so callers can measure wall-clock latency around each step.
final class WatchBleCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {

    private let log = Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "ble")

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var linkMachine = BleLinkMachine()
    private var discoveredWatchService: CBService?
    private var lastDiscoveredPeripheral: CBPeripheral?
    // Delegate callbacks must not run on the main queue (the synchronous
    // measurement methods below block a semaphore); run them on a private queue.
    private let bleQueue = DispatchQueue(label: "io.github.marcoslor.watchunlock.ble") // gcd: CBCentralManager delivers its callbacks on a dispatch queue

    private var chPublicKeys: CBCharacteristic?
    private var chStatus: CBCharacteristic?
    private var chSignReq: CBCharacteristic?
    private var chSignRsp: CBCharacteristic?
    private var chEcdhReq: CBCharacteristic?
    private var chEcdhRsp: CBCharacteristic?

    private var scanDone: ((Result<CBPeripheral, Error>) -> Void)?
    private var prepareDone: ((Result<Void, Error>) -> Void)?
    private var writeDone: ((Result<Void, Error>) -> Void)?
    private var readDone: ((Result<Data, Error>) -> Void)?
    private var rssiDone: ((Result<Int, Error>) -> Void)?

    // MARK: - Scan / connect / prepare

    func scan(timeout: TimeInterval) -> Result<CBPeripheral, Error> {
        // Create the central ONCE and keep it alive, coordinated through `BleLinkMachine`
        // on `bleQueue` so no races exist between caller threads and delegate callbacks.
        let sem = DispatchSemaphore(value: 0)
        var result: Result<CBPeripheral, Error> = .failure(BLEError.timedOut)
        bleQueue.sync { // gcd: serialize BleLinkMachine state transitions on the central delegate queue
            scanDone = { r in result = r; sem.signal() }
            let actions = linkMachine.handle(.scanRequested(
                centralCreated: manager != nil,
                isPoweredOn: manager?.state == .poweredOn,
            ))
            executeBleActions(actions)
        }
        _ = sem.wait(timeout: .now() + timeout)
        return result
    }

    func connectAndPrepare(_ p: CBPeripheral, timeout: TimeInterval) -> Result<Void, Error> {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Void, Error> = .failure(BLEError.timedOut)
        bleQueue.sync { // gcd: serialize BleLinkMachine state transitions on the central delegate queue
            peripheral = p
            p.delegate = self
            prepareDone = { r in result = r; sem.signal() }
            let actions = linkMachine.handle(.connectRequested)
            executeBleActions(actions)
        }
        _ = sem.wait(timeout: .now() + timeout)
        return result
    }

    private func executeBleActions(_ actions: [BleLinkMachine.Action]) {
        for action in actions {
            switch action {
            case .createCentralManager:
                log.info("creating CBCentralManager (first use may trigger the Bluetooth TCC prompt)")
                manager = CBCentralManager(delegate: self, queue: bleQueue)
            case .startCoreBluetoothScan:
                manager?.scanForPeripherals(withServices: [CBUUID(string: WatchProtocol.serviceUUID)], options: nil)
            case .stopCoreBluetoothScan:
                manager?.stopScan()
            case .failScan(let reason):
                let err: BLEError = (reason == .poweredOff) ? .bluetoothOff : .notAuthorized
                scanDone?(.failure(err))
                scanDone = nil
            case .completeScanWithPeripheral:
                if let p = lastDiscoveredPeripheral {
                    scanDone?(.success(p))
                    scanDone = nil
                }
            case .connectPeripheral:
                if let peripheral {
                    manager?.connect(peripheral, options: nil)
                }
            case .discoverWatchService:
                peripheral?.discoverServices([CBUUID(string: WatchProtocol.serviceUUID)])
            case .discoverAllCharacteristics:
                if let svc = discoveredWatchService {
                    peripheral?.discoverCharacteristics(nil, for: svc)
                }
            case .completePrepareSuccess:
                prepareDone?(.success(()))
                prepareDone = nil
            case .failPrepare:
                prepareDone?(.failure(BLEError.connectFailed))
                prepareDone = nil
            case .cancelPeripheralConnection:
                if let peripheral { manager?.cancelPeripheralConnection(peripheral) }
            case .failInFlightOperations:
                writeDone?(.failure(BLEError.disconnected)); writeDone = nil
                readDone?(.failure(BLEError.disconnected)); readDone = nil
            }
        }
    }

    // MARK: - Operations (write request -> read response)

    /// Signs a 32-byte digest (variant 0 = default key, 1 = unlocked-required key).
    func sign(digest: Data, variant: UInt8, timeout: TimeInterval) -> Result<Data, Error> {
        guard let chSignReq, let chSignRsp else { return .failure(BLEError.notPrepared) }
        var payload = Data([variant])
        payload.append(digest)
        let frame = WatchFraming.legacyEncode(type: WatchFraming.typeSign, payload: payload)

        if case .failure(let e) = write(frame, to: chSignReq, timeout: timeout) { return .failure(e) }
        return read(chSignRsp, timeout: timeout).flatMap(Self.unwrap)
    }

    /// Raw ECDH: send a 65-byte peer point, receive the 32-byte raw secret.
    func ecdh(peerPoint: Data, variant: UInt8, timeout: TimeInterval) -> Result<Data, Error> {
        guard let chEcdhReq, let chEcdhRsp else { return .failure(BLEError.notPrepared) }
        var payload = Data([variant])
        payload.append(peerPoint)
        let frame = WatchFraming.legacyEncode(type: WatchFraming.typeEcdh, payload: payload)

        if case .failure(let e) = write(frame, to: chEcdhReq, timeout: timeout) { return .failure(e) }
        return read(chEcdhRsp, timeout: timeout).flatMap(Self.unwrap)
    }

    func readPublicKeys(timeout: TimeInterval) -> Result<Data, Error> {
        guard let chPublicKeys else { return .failure(BLEError.notPrepared) }
        return read(chPublicKeys, timeout: timeout).flatMap(Self.unwrap)
    }

    func readStatus(timeout: TimeInterval) -> Result<Data, Error> {
        guard let chStatus else { return .failure(BLEError.notPrepared) }
        return read(chStatus, timeout: timeout).flatMap(Self.unwrap)
    }

    /// Which request/response characteristic pair a raw request goes to.
    enum Channel { case main, ecdh }

    /// Writes an already-framed request and returns the raw response frame
    /// (the caller decrypts and checks it).
    func request(_ frame: Data, channel: Channel = .main, timeout: TimeInterval) -> Result<Data, Error> {
        let pair = channel == .main ? (chSignReq, chSignRsp) : (chEcdhReq, chEcdhRsp)
        guard let req = pair.0, let rsp = pair.1 else { return .failure(BLEError.notPrepared) }
        if case .failure(let e) = write(frame, to: req, timeout: timeout) { return .failure(e) }
        return read(rsp, timeout: timeout)
    }

    /// RSSI of the connected watch (dBm), via `readRSSI`.
    func readRSSI(timeout: TimeInterval) -> Result<Int, Error> {
        guard let peripheral, peripheral.state == .connected else { return .failure(BLEError.notPrepared) }
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Int, Error> = .failure(BLEError.timedOut)
        rssiDone = { r in result = r; sem.signal() }
        peripheral.readRSSI()
        if sem.wait(timeout: .now() + timeout) == .timedOut { return .failure(BLEError.timedOut) }
        return result
    }

    var isConnected: Bool { peripheral?.state == .connected }

    /// Called (on the BLE queue) when the link drops.
    var onDisconnect: (() -> Void)?

    /// RSSI seen in the advertisement that `scan` stopped on.
    private(set) var lastAdvertisedRSSI: Int?

    /// Legacy (v1-style) response unwrapping: error frames become failures.
    static func unwrap(_ raw: Data) -> Result<Data, Error> {
        guard let f = WatchFraming.decode(raw) else { return .failure(BLEError.badFrame) }
        if f.type == WatchFraming.typeError {
            return .failure(BLEError.watchRejected(String(data: f.payload, encoding: .utf8) ?? "unknown"))
        }
        return .success(f.payload)
    }

    private func write(_ data: Data, to ch: CBCharacteristic, timeout: TimeInterval) -> Result<Void, Error> {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Void, Error> = .failure(BLEError.timedOut)
        writeDone = { r in result = r; sem.signal() }
        peripheral?.writeValue(data, for: ch, type: .withResponse)
        if sem.wait(timeout: .now() + timeout) == .timedOut { return .failure(BLEError.timedOut) }
        return result
    }

    private func read(_ ch: CBCharacteristic, timeout: TimeInterval) -> Result<Data, Error> {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(BLEError.timedOut)
        readDone = { r in result = r; sem.signal() }
        peripheral?.readValue(for: ch)
        if sem.wait(timeout: .now() + timeout) == .timedOut { return .failure(BLEError.timedOut) }
        return result
    }

    func disconnect() {
        bleQueue.sync { // gcd: serialize BleLinkMachine disconnect on the central delegate queue
            let actions = linkMachine.handle(.disconnectRequested)
            executeBleActions(actions)
            peripheral = nil
            discoveredWatchService = nil
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log.info("central state \(central.state.rawValue, privacy: .public)")
        let actions: [BleLinkMachine.Action]
        switch central.state {
        case .poweredOn:
            actions = linkMachine.handle(.centralStateChangedToPoweredOn)
        case .unauthorized:
            log.error("Bluetooth TCC unauthorized/denied for this process")
            actions = linkMachine.handle(.centralStateChangedUnavailable(.unauthorized))
        case .poweredOff:
            actions = linkMachine.handle(.centralStateChangedUnavailable(.poweredOff))
        case .unsupported:
            actions = linkMachine.handle(.centralStateChangedUnavailable(.unsupported))
        default:
            actions = linkMachine.handle(.centralStateChangedTransient)
        }
        executeBleActions(actions)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        log.info("discovered \(peripheral.identifier.uuidString, privacy: .public) rssi=\(RSSI, privacy: .public)")
        lastAdvertisedRSSI = RSSI.intValue
        lastDiscoveredPeripheral = peripheral
        executeBleActions(linkMachine.handle(.peripheralDiscovered))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log.info("connected \(peripheral.identifier.uuidString, privacy: .public)")
        executeBleActions(linkMachine.handle(.didConnect))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let code = (error as NSError?)?.code ?? -1
        log.error("connect failed code=\(code, privacy: .public)")
        executeBleActions(linkMachine.handle(.didFailToConnect))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let code = (error as NSError?)?.code ?? 0
        log.info("disconnected code=\(code, privacy: .public)")
        executeBleActions(linkMachine.handle(.didDisconnect))
        onDisconnect?()
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if error != nil {
            executeBleActions(linkMachine.handle(.serviceDiscoveryFailed))
            return
        }
        let uuids = (peripheral.services ?? []).map { $0.uuid.uuidString }
        log.info("discovered services: \(uuids.joined(separator: ","), privacy: .public)")
        discoveredWatchService = peripheral.services?.first(where: {
            $0.uuid.uuidString.uppercased() == WatchProtocol.serviceUUID.uppercased()
        })
        executeBleActions(linkMachine.handle(.servicesDiscovered(foundWatchService: discoveredWatchService != nil)))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if error != nil {
            executeBleActions(linkMachine.handle(.characteristicDiscoveryFailed))
            return
        }
        chPublicKeys = nil; chStatus = nil; chSignReq = nil; chSignRsp = nil; chEcdhReq = nil; chEcdhRsp = nil
        var found = 0
        for c in service.characteristics ?? [] {
            switch c.uuid.uuidString.uppercased() {
            case WatchProtocol.charPublicKeys.uppercased(): chPublicKeys = c; found += 1
            case WatchProtocol.charStatus.uppercased(): chStatus = c; found += 1
            case WatchProtocol.charSignReq.uppercased(): chSignReq = c; found += 1
            case WatchProtocol.charSignRsp.uppercased(): chSignRsp = c; found += 1
            case WatchProtocol.charEcdhReq.uppercased(): chEcdhReq = c; found += 1
            case WatchProtocol.charEcdhRsp.uppercased(): chEcdhRsp = c; found += 1
            default: break
            }
        }
        log.info("discovered \(found, privacy: .public) characteristics")
        let allRequired = (chSignReq != nil && chSignRsp != nil && chEcdhReq != nil && chEcdhRsp != nil)
        executeBleActions(linkMachine.handle(.characteristicsDiscovered(allRequiredFound: allRequired)))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        writeDone?(error.map { .failure($0) } ?? .success(()))
        writeDone = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { readDone?(.failure(error)); readDone = nil; return }
        guard let value = characteristic.value else { readDone?(.failure(BLEError.badFrame)); readDone = nil; return }
        readDone?(.success(value))   // raw frame; callers decode/authenticate
        readDone = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        rssiDone?(error.map { .failure($0) } ?? .success(RSSI.intValue))
        rssiDone = nil
    }

    enum BLEError: Error, CustomStringConvertible {
        case timedOut, notPrepared, connectFailed, serviceNotFound, badFrame
        case notAuthorized, bluetoothOff, disconnected
        case watchRejected(String)

        var description: String {
            switch self {
            case .timedOut: return "timed out"
            case .notPrepared: return "not prepared"
            case .connectFailed: return "connect failed"
            case .serviceNotFound: return "service not found"
            case .badFrame: return "bad frame"
            case .notAuthorized: return "Bluetooth not authorized (TCC)"
            case .bluetoothOff: return "Bluetooth is off"
            case .disconnected: return "disconnected"
            case .watchRejected(let s): return "watch rejected: \(s)"
            }
        }
    }
}
