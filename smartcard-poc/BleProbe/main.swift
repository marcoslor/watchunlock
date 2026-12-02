import Foundation

// BleProbe — measures the BLE link to the watch (R3/R4). Standalone CLI that
// reuses the same WatchBleCentral class the Agent owns.
//
// Usage:
//   BleProbe [--rounds N]                       one-shot R3 measurement
//   BleProbe --soak-minutes M [--interval S]    R4 soak: one request every S
//                                               seconds for M minutes, logging
//                                               success rate + latency, with
//                                               reconnect on failure.

let args = CommandLine.arguments

func intArg(_ name: String, _ def: Int) -> Int {
    guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Int(args[i + 1]) else { return def }
    return v
}

if args.contains("--soak-minutes") {
    soak(minutes: intArg("--soak-minutes", 60), intervalSec: intArg("--interval", 60))
    exit(0)
}

let rounds = intArg("--rounds", 50)
print("BleProbe rounds=\(rounds)")
BleMeasure.run(rounds: rounds)
