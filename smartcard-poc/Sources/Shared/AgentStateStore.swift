import Foundation

/// Non-sensitive agent status shared with WatchUnlock.app (CONV-WU-05, MAC-1, MAC-7).
/// Never stores names, keys, nonces, MACs or PINs.
struct AgentStatusSnapshot: Codable, Equatable {
    enum AttemptOutcome: String, Codable, Equatable {
        case ready
        case notNearby
        case paused
    }

    var lastAttemptOutcome: AttemptOutcome
    var lastRefusalCode: String?
    var lastReachableAt: TimeInterval?
    var axTrusted: Bool
    var unlockedCount: UInt64
    var lastUnlockedAt: TimeInterval?

    static let initial = AgentStatusSnapshot(
        lastAttemptOutcome: .ready,
        lastRefusalCode: nil,
        lastReachableAt: nil,
        axTrusted: false,
        unlockedCount: 0,
        lastUnlockedAt: nil,
    )
}

enum NeedsAttentionReason: String, Equatable, CaseIterable {
    case accessibilityOff
    case certificatesMissing
    case scAuthMissing
    case watchUnpaired
    case watchUnreachableOver24h

    var message: String {
        switch self {
        case .accessibilityOff: return "Allow Typing in System Settings"
        case .certificatesMissing: return "Watch certificates missing"
        case .scAuthMissing: return "Login link missing"
        case .watchUnpaired: return "Watch is no longer paired"
        case .watchUnreachableOver24h: return "Watch unreachable for over 24 hours"
        }
    }
}

/// Derived menu bar state (docs/specs/mac-app.md, MAC-1, MAC-7, UX.md §6, DESIGN.md §1).
enum MenuBarState: Equatable {
    case ready
    case notNearby
    case paused
    case needsAttention([NeedsAttentionReason])

    static let unreachableThresholdSeconds: TimeInterval = 24 * 60 * 60

    /// `cardNeedsRepair` means the watch's certificates are missing, so the agent
    /// can't add the card for an attempt. A card that is merely not registered is
    /// the normal state between attempts (UNLOCK-26) and is no reason here.
    static func derive(
        axTrusted: Bool,
        cardNeedsRepair: Bool,
        scAuthMissing: Bool,
        watchUnpaired: Bool = false,
        lastReachableAt: TimeInterval?,
        now: TimeInterval,
        unlockWithWatchOn: Bool,
        watchPaused: Bool,
        lastAttemptNotNearby: Bool,
    ) -> MenuBarState {
        var reasons: [NeedsAttentionReason] = []
        if !axTrusted { reasons.append(.accessibilityOff) }
        if cardNeedsRepair { reasons.append(.certificatesMissing) }
        if scAuthMissing { reasons.append(.scAuthMissing) }
        if watchUnpaired { reasons.append(.watchUnpaired) }
        if let lastReachableAt, (now - lastReachableAt) > unreachableThresholdSeconds {
            reasons.append(.watchUnreachableOver24h)
        }
        if !reasons.isEmpty {
            return .needsAttention(reasons)
        }
        if !unlockWithWatchOn || watchPaused {
            return .paused
        }
        if lastAttemptNotNearby {
            return .notNearby
        }
        return .ready
    }

    var label: String {
        switch self {
        case .ready: return "Ready"
        case .notNearby: return "Not nearby"
        case .paused: return "Paused"
        case .needsAttention: return "Needs attention"
        }
    }

    /// Template SF Symbol name from docs/DESIGN.md §1.
    var sfSymbolName: String {
        switch self {
        case .ready: return "lock.open"
        case .notNearby: return "lock"
        case .paused: return "lock.slash"
        case .needsAttention: return "lock.trianglebadge.exclamationmark"
        }
    }

    var needsAttentionReasons: [NeedsAttentionReason] {
        if case .needsAttention(let reasons) = self { return reasons }
        return []
    }
}

enum AgentStateStore {
    static let fileName = "agent-state.json"
    static let showToastFileName = "show-toast.txt"

    static func fileURL() -> URL? {
        (try? KeyStore.storageDirectory())?.appendingPathComponent(fileName)
    }

    static func load() -> AgentStatusSnapshot {
        guard let url = fileURL(),
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(AgentStatusSnapshot.self, from: data) else {
            return .initial
        }
        return snap
    }

    static func save(_ snapshot: AgentStatusSnapshot) {
        guard let url = fileURL(),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func showToastURL() -> URL? {
        (try? KeyStore.storageDirectory())?.appendingPathComponent(showToastFileName)
    }

    static func isShowToastEnabled() -> Bool {
        guard let url = showToastURL(),
              let s = try? String(contentsOf: url, encoding: .utf8) else {
            return true // on by default (UX.md §2)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines) != "off"
    }

    static func setShowToastEnabled(_ enabled: Bool) {
        guard let url = showToastURL() else { return }
        try? (enabled ? "on\n" : "off\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
