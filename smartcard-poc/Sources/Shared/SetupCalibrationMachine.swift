import Foundation

/// Pure state machine owning silent setup RSSI calibration and BLE sampler
/// exclusivity (RANGE-1, RANGE-2, PAIR-9, MAC-9).
///
/// Crucially, `WatchUnlock.app` must NEVER hold a BLE connection to the watch
/// during `.loginLink` (where `WatchUnlockAgent` needs the watch's single BLE
/// connection to approve and sign) or from `.tryIt` onward (where `WatchUnlockAgent`
/// owns the link exclusively to unlock the lock screen, and `rssi-threshold.txt`
/// must already be persisted).
struct SetupCalibrationMachine: Equatable {
    enum State: Equatable {
        case idle
        case sampling(samples: [Int])
        case pausedForAgent(samples: [Int])
        case calibrated(threshold: Int, sampleCount: Int)
    }

    enum Event: Equatable {
        case stepChanged(SetupStepMachine.Step, isPaired: Bool)
        case sampleRecorded(Int)
        case loginLinkStarted
        case loginLinkFailed
        case windowClosed
        case reset
    }

    enum Action: Equatable {
        case startSampler
        case stopSamplerAndDisconnect
        case persistCalibration(samples: [Int], setting: RangeSetting)
    }

    private(set) var state: State = .idle
    var rangeSetting: RangeSetting = .room

    init(state: State = .idle, rangeSetting: RangeSetting = .room) {
        self.state = state
        self.rangeSetting = rangeSetting
    }

    var sampleCount: Int {
        switch state {
        case .idle: return 0
        case .sampling(let s), .pausedForAgent(let s): return s.count
        case .calibrated(_, let count): return count
        }
    }

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (_, .reset):
            let wasSampling: Bool = {
                if case .sampling = state { return true }
                return false
            }()
            state = .idle
            return wasSampling ? [.stopSamplerAndDisconnect] : []

        case (.calibrated, _):
            // Once calibrated for this setup run, never reopen the setup BLE sampler.
            return []

        case (.idle, .stepChanged(let step, let isPaired)):
            switch step {
            case .welcome, .watchApp:
                return []
            case .pair:
                if isPaired {
                    state = .sampling(samples: [])
                    return [.startSampler]
                }
                return []
            case .loginLink:
                state = .pausedForAgent(samples: [])
                return [.stopSamplerAndDisconnect]
            case .typing:
                guard isPaired else { return [] }
                state = .sampling(samples: [])
                return [.startSampler]
            case .tryIt, .done:
                guard isPaired else { return [] }
                return finalize(samples: [], wasSampling: false)
            }

        case (.sampling(let samples), .sampleRecorded(let rssi)):
            var updated = samples
            updated.append(rssi)
            state = .sampling(samples: updated)
            return []

        case (.pausedForAgent, .sampleRecorded):
            return []

        case (.idle, .sampleRecorded):
            return []

        case (.sampling(let samples), .loginLinkStarted):
            state = .pausedForAgent(samples: samples)
            return [.stopSamplerAndDisconnect]

        case (.idle, .loginLinkStarted):
            state = .pausedForAgent(samples: [])
            return [.stopSamplerAndDisconnect]

        case (.pausedForAgent, .loginLinkStarted):
            return [.stopSamplerAndDisconnect]

        case (.pausedForAgent, .loginLinkFailed):
            // Stay paused on Login Link step so the user's next Try Again has a free BLE slot.
            return []

        case (.sampling, .loginLinkFailed), (.idle, .loginLinkFailed):
            return []

        case (.sampling(let samples), .stepChanged(let step, _)):
            switch step {
            case .welcome, .watchApp:
                state = .idle
                return [.stopSamplerAndDisconnect]
            case .pair, .typing:
                return []
            case .loginLink:
                state = .pausedForAgent(samples: samples)
                return [.stopSamplerAndDisconnect]
            case .tryIt, .done:
                // Finalize BEFORE Try it so WatchUnlockAgent has exclusive BLE access
                // and uses the newly calibrated threshold on the very first unlock!
                return finalize(samples: samples, wasSampling: true)
            }

        case (.pausedForAgent(let samples), .stepChanged(let step, let isPaired)):
            switch step {
            case .welcome, .watchApp:
                state = .idle
                return []
            case .loginLink:
                return []
            case .pair, .typing:
                guard isPaired else { return [] }
                state = .sampling(samples: samples)
                return [.startSampler]
            case .tryIt, .done:
                return finalize(samples: samples, wasSampling: false)
            }

        case (.idle, .windowClosed):
            return []

        case (.sampling(let samples), .windowClosed):
            return finalize(samples: samples, wasSampling: true)

        case (.pausedForAgent(let samples), .windowClosed):
            if samples.isEmpty {
                state = .idle
                return []
            }
            return finalize(samples: samples, wasSampling: false)
        }
    }

    private mutating func finalize(samples: [Int], wasSampling: Bool) -> [Action] {
        let baseline = RssiPolicy.computeBaseline(samples: samples)
        let threshold = RssiPolicy.computeThreshold(baseline: baseline, setting: rangeSetting)
        state = .calibrated(threshold: threshold, sampleCount: samples.count)
        var actions: [Action] = []
        if wasSampling {
            actions.append(.stopSamplerAndDisconnect)
        }
        actions.append(.persistCalibration(samples: samples, setting: rangeSetting))
        return actions
    }
}
