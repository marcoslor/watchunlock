import Foundation

/// Range setting in Settings → Watch (RANGE-1..4, RANGE-8, UX.md §3).
enum RangeSetting: String, CaseIterable, Codable, Equatable {
    case close
    case room
    case wide

    /// Margin subtracted from the setup keyboard median (RANGE-4).
    var marginDb: Int {
        switch self {
        case .close: return 12
        case .room: return 17
        case .wide: return 22
        }
    }

    var title: String {
        switch self {
        case .close: return "Close"
        case .room: return "Room"
        case .wide: return "Wide"
        }
    }

    var subtitle: String {
        switch self {
        case .close: return "Close to your Mac"
        case .room: return "Anywhere in this room"
        case .wide: return "Wider area"
        }
    }
}

/// Pure proximity policy and persistence (RANGE-2, RANGE-3, RANGE-4, NFR range_threshold_dbm).
enum RssiPolicy {
    static let defaultThreshold = -70
    static let defaultFallbackBaseline = -53
    static let minimumSetupSamples = 8
    static let range = -75 ... -62
    static let margin = RangeSetting.room.marginDb
    static let borderlineDelta = 5

    static func fileURL() -> URL? {
        (try? KeyStore.storageDirectory())?.appendingPathComponent("rssi-threshold.txt")
    }

    static func baselineURL() -> URL? {
        (try? KeyStore.storageDirectory())?.appendingPathComponent("rssi-baseline.txt")
    }

    static func rangeSettingURL() -> URL? {
        (try? KeyStore.storageDirectory())?.appendingPathComponent("rssi-range.txt")
    }

    /// Median of setup readings when at least 8 samples were captured; nil otherwise (RANGE-2).
    static func computeBaseline(samples: [Int]) -> Int? {
        guard samples.count >= minimumSetupSamples else { return nil }
        let sorted = samples.sorted()
        return sorted[sorted.count / 2]
    }

    /// Clamped threshold from baseline and range setting (RANGE-2, RANGE-4, NFR range_threshold_dbm).
    static func computeThreshold(baseline: Int?, setting: RangeSetting) -> Int {
        guard let baseline else {
            // Fewer than 8 samples -> -70 dBm for the default Room setting;
            // Close/Wide adjust symmetrically around the -53 dBm fallback baseline.
            let raw = defaultFallbackBaseline - setting.marginDb
            return clamp(raw)
        }
        return clamp(baseline - setting.marginDb)
    }

    static func clamp(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// RANGE-3: second read only when first reading is valid and within 5 dB of threshold.
    static func needsSecondRead(firstRssi: Int, threshold: Int) -> Bool {
        firstRssi != -127 && abs(firstRssi - threshold) <= borderlineDelta
    }

    /// RANGE-3: evaluates one or two RSSI readings against the threshold.
    static func isInRange(firstRssi: Int, secondRssi: Int?, threshold: Int) -> (allowed: Bool, effectiveRssi: Int) {
        let effective: Int
        if let secondRssi, needsSecondRead(firstRssi: firstRssi, threshold: threshold) {
            effective = Int((Double(firstRssi + secondRssi) / 2.0).rounded(.down))
        } else {
            effective = firstRssi
        }
        return (effective >= threshold, effective)
    }

    static func loadBaseline() -> Int? {
        guard let url = baselineURL(),
              let s = try? String(contentsOf: url, encoding: .utf8),
              let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return v
    }

    static func loadRangeSetting() -> RangeSetting {
        guard let url = rangeSettingURL(),
              let s = try? String(contentsOf: url, encoding: .utf8),
              let v = RangeSetting(rawValue: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .room }
        return v
    }

    static func saveRangeSetting(_ setting: RangeSetting) throws {
        guard let url = rangeSettingURL() else { throw CocoaError(.fileNoSuchFile) }
        try "\(setting.rawValue)\n".write(to: url, atomically: true, encoding: .utf8)
        let effective = computeThreshold(baseline: loadBaseline(), setting: setting)
        try save(effective)
    }

    static func saveCalibration(samples: [Int]) throws -> Int {
        let measured = computeBaseline(samples: samples)
        if let measured, let bUrl = baselineURL() {
            try "\(measured)\n".write(to: bUrl, atomically: true, encoding: .utf8)
        }
        let effectiveBaseline = measured ?? loadBaseline()
        let threshold = computeThreshold(baseline: effectiveBaseline, setting: loadRangeSetting())
        try save(threshold)
        return threshold
    }

    static func threshold() -> Int {
        if let url = fileURL(), let s = try? String(contentsOf: url, encoding: .utf8),
           let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return clamp(v)
        }
        return computeThreshold(baseline: loadBaseline(), setting: loadRangeSetting())
    }

    static func save(_ v: Int) throws {
        guard let url = fileURL() else { throw CocoaError(.fileNoSuchFile) }
        try "\(clamp(v))\n".write(to: url, atomically: true, encoding: .utf8)
    }
}
