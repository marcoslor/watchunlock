import Foundation

/// Per-pair proximity calibration: with the watch on the wrist and the hands on
/// the keyboard, sample the Mac-side RSSI (~1/s) and save
/// threshold = median - RssiPolicy.margin, clamped to RssiPolicy.range.
enum RssiCalibration {
    static func run(seconds: Int) -> Int32 {
        print("RSSI calibration: keep the watch on your wrist and your hands on the keyboard for \(seconds) s…")
        let link = WatchRemoteSigner()
        guard link.connectNow() != nil else { print("CALIBRATION FAILED: watch unreachable"); return 1 }
        var samples: [Int] = []
        let end = Date().addingTimeInterval(TimeInterval(seconds))
        while Date() < end {
            if let r = link.readRSSIOnce() { samples.append(r) } else { usleep(300_000) }
        }
        link.disconnect()
        guard samples.count >= 3 else { print("CALIBRATION FAILED: only \(samples.count) samples"); return 1 }
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        let raw = median - RssiPolicy.margin
        let t = min(max(raw, RssiPolicy.range.lowerBound), RssiPolicy.range.upperBound)
        do { try RssiPolicy.save(t) } catch { print("CALIBRATION FAILED: \(error)"); return 1 }
        print("RSSI at keyboard: median \(median) dBm (n=\(samples.count), \(sorted.first!)…\(sorted.last!)). Threshold saved: \(t) dBm\(raw != t ? " (clamped from \(raw))" : "").")
        return 0
    }
}
