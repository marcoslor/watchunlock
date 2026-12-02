import Foundation

/// Pure BLE central connection & GATT preparation state machine for `WatchBleCentral`.
/// Replaces implicit `pendingScan` boolean and ad-hoc central/peripheral delegate state.
struct BleLinkMachine: Equatable {
    enum State: Equatable {
        case uninitialized
        case waitingForPowerOn(scanRequested: Bool)
        case idle
        case scanning
        case connecting
        case discoveringServices
        case discoveringCharacteristics
        case ready
        case bluetoothUnavailable(Reason)
    }

    enum Reason: Equatable {
        case unauthorized
        case poweredOff
        case unsupported
    }

    enum Event: Equatable {
        case scanRequested(centralCreated: Bool, isPoweredOn: Bool)
        case centralStateChangedToPoweredOn
        case centralStateChangedUnavailable(Reason)
        case centralStateChangedTransient
        case peripheralDiscovered
        case connectRequested
        case didConnect
        case didFailToConnect
        case servicesDiscovered(foundWatchService: Bool)
        case serviceDiscoveryFailed
        case characteristicsDiscovered(allRequiredFound: Bool)
        case characteristicDiscoveryFailed
        case disconnectRequested
        case didDisconnect
    }

    enum Action: Equatable {
        case createCentralManager
        case startCoreBluetoothScan
        case stopCoreBluetoothScan
        case failScan(Reason)
        case completeScanWithPeripheral
        case connectPeripheral
        case discoverWatchService
        case discoverAllCharacteristics
        case completePrepareSuccess
        case failPrepare
        case cancelPeripheralConnection
        case failInFlightOperations
    }

    private(set) var state: State = .uninitialized

    init(state: State = .uninitialized) {
        self.state = state
    }

    var isReady: Bool { state == .ready }

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (_, .scanRequested(false, _)):
            state = .waitingForPowerOn(scanRequested: true)
            return [.createCentralManager]

        case (_, .scanRequested(_, true)):
            state = .scanning
            return [.startCoreBluetoothScan]

        case (_, .scanRequested(true, false)):
            if case .bluetoothUnavailable(let reason) = state {
                return [.failScan(reason)]
            }
            state = .waitingForPowerOn(scanRequested: true)
            return []

        case (.waitingForPowerOn(let wantScan), .centralStateChangedToPoweredOn):
            if wantScan {
                state = .scanning
                return [.startCoreBluetoothScan]
            }
            state = .idle
            return []

        case (_, .centralStateChangedToPoweredOn):
            if case .bluetoothUnavailable = state {
                state = .idle
            }
            return []

        case (.waitingForPowerOn(let wantScan), .centralStateChangedUnavailable(let reason)):
            state = .bluetoothUnavailable(reason)
            return wantScan ? [.failScan(reason)] : []

        case (.scanning, .centralStateChangedUnavailable(let reason)):
            state = .bluetoothUnavailable(reason)
            return [.failScan(reason)]

        case (_, .centralStateChangedUnavailable(let reason)):
            let hadActiveLink = (state == .connecting || state == .discoveringServices || state == .discoveringCharacteristics || state == .ready)
            state = .bluetoothUnavailable(reason)
            return hadActiveLink ? [.failPrepare, .failInFlightOperations] : []

        case (_, .centralStateChangedTransient):
            return []

        case (.scanning, .peripheralDiscovered):
            state = .idle
            return [.stopCoreBluetoothScan, .completeScanWithPeripheral]

        case (_, .peripheralDiscovered):
            return []

        case (_, .connectRequested):
            state = .connecting
            return [.connectPeripheral]

        case (.connecting, .didConnect):
            state = .discoveringServices
            return [.discoverWatchService]

        case (_, .didConnect):
            return []

        case (.connecting, .didFailToConnect):
            state = .idle
            return [.failPrepare]

        case (_, .didFailToConnect):
            return []

        case (.discoveringServices, .servicesDiscovered(true)):
            state = .discoveringCharacteristics
            return [.discoverAllCharacteristics]

        case (.discoveringServices, .servicesDiscovered(false)),
             (.discoveringServices, .serviceDiscoveryFailed):
            state = .idle
            return [.cancelPeripheralConnection, .failPrepare]

        case (_, .servicesDiscovered), (_, .serviceDiscoveryFailed):
            return []

        case (.discoveringCharacteristics, .characteristicsDiscovered(true)):
            state = .ready
            return [.completePrepareSuccess]

        case (.discoveringCharacteristics, .characteristicsDiscovered(false)),
             (.discoveringCharacteristics, .characteristicDiscoveryFailed):
            state = .idle
            return [.cancelPeripheralConnection, .failPrepare]

        case (_, .characteristicsDiscovered), (_, .characteristicDiscoveryFailed):
            return []

        case (_, .disconnectRequested):
            var actions: [Action] = []
            if state == .scanning {
                actions.append(.stopCoreBluetoothScan)
            }
            if state == .connecting || state == .discoveringServices || state == .discoveringCharacteristics || state == .ready {
                actions.append(.cancelPeripheralConnection)
            }
            switch state {
            case .uninitialized, .bluetoothUnavailable:
                break
            default:
                state = .idle
            }
            return actions

        case (_, .didDisconnect):
            if case .bluetoothUnavailable = state {
                return [.failInFlightOperations]
            }
            let wasPreparing = (state == .connecting || state == .discoveringServices || state == .discoveringCharacteristics)
            if state != .uninitialized {
                state = .idle
            }
            return wasPreparing ? [.failPrepare, .failInFlightOperations] : [.failInFlightOperations]
        }
    }
}
