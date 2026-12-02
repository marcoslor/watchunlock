import Foundation

/// Shared constants used by both the host app and the token extension.
///
/// NOTE ON STORAGE (POC only): the private key is written to a shared directory
/// so the extension can load it. Today that key is software-generated on the
/// Mac. In the real product the private key will live on the watch and the
/// extension's `RemoteSigner` will forward operations over Bluetooth LE, so the
/// Mac will never hold the private key at all. See `KeyStore` and
/// `RemoteSigner`.
enum TokenConstants {
    /// The token driver class ID. This MUST match the extension's
    /// `com.apple.ctk.class-id` Info.plist value, which we set to the
    /// extension's bundle identifier.
    static let classID = "io.github.marcoslor.watchunlock.token"

    /// A unique, persistent identifier for this one token instance.
    static let instanceID = "io.github.marcoslor.watchunlock.token.instance-1"

    /// Object IDs for the key and certificate we export. Any plist-compatible,
    /// stable string works; these are what the token session receives as
    /// `keyObjectID` in the sign/decrypt callbacks.
    static let keyObjectID = "key-1"
    static let certObjectID = "cert-1"
    static let wrapKeyObjectID = "key-2"
    static let wrapCertObjectID = "cert-2"

    /// App group for shared storage (used when a provisioning profile makes the
    /// group available). With the local/ad-hoc signing used for this POC there
    /// is usually no provisioning profile, so `KeyStore` falls back to a
    /// per-user directory instead.
    static let appGroupID = "group.io.github.marcoslor.watchunlock"

    /// Directory name under `~/Library/Application Support` used as the
    /// fallback shared-storage location.
    static let storageDirectoryName = "WatchUnlock"

    /// os_log subsystem. Read the extension's logs with:
    ///   log stream --predicate 'subsystem == "io.github.marcoslor.watchunlock.token"'
    static let logSubsystem = "io.github.marcoslor.watchunlock.token"

    /// Mach service name for the Agent (LaunchAgent) that the extension and
    /// TokenProbe connect to. Primary name is app-group-prefixed (allowed by
    /// the sandbox when the group is authorized); if ad-hoc signing does not
    /// honor the group, fall back to a global name plus the
    /// `com.apple.security.temporary-exception.mach-lookup.global-name`
    /// entitlement (see Extension/SmartCardPocToken.entitlements).
    static let agentMachServiceName = "group.io.github.marcoslor.watchunlock.agent"

    /// `configurationData` key whose boolean presence routes the token's
    /// operations through the Agent (`XPCRemoteSigner`) instead of a local
    /// software key.
    static let configKeyUseAgent = "useAgent"

    /// `configurationData` key whose boolean presence tells the extension the
    /// Agent should forward operations to the watch over BLE (no private keys
    /// anywhere on the Mac). The Agent decides via `agentModeFileName`.
    static let configKeyUseWatch = "useWatch"

    /// File in the shared storage directory that selects the Agent's backend:
    /// "watch" (forward to the watch) or "local" (software keys on the Mac).
    static let agentModeFileName = "agent-mode.txt"
    /// PAIR-15: the agent writes "reached" here once it is connected to the
    /// watch and has sent the approval request, so setup only then asks the
    /// person to approve on their watch.
    static let cardPrepPhaseFileName = "card-prep-phase.txt"

    /// Bundle identifier of the v0 WatchUnlock Mac app and its bundled SMAppService agent plist.
    static let macAppBundleID = "io.github.marcoslor.watchunlock"
    static let agentPlistName = "io.github.marcoslor.watchunlock.agent.plist"

    /// Path to macOS's smart-card account pairing utility (PAIR-9, PAIR-11, MAC-6).
    static let scAuthExecutablePath = "/usr/sbin/sc_auth"
    static let launchctlExecutablePath = "/bin/launchctl"

    /// Builds the root shell command for `NSAppleScript ... with administrator privileges`.
    /// `NSAppleScript` executes in the root/system Mach bootstrap where `ctkbind` would talk to
    /// system `_ctkd` instead of the logged-in user's `ctkd` (causing exit 255). `launchctl asuser`
    /// adopts the user's Mach bootstrap while preserving `euid == 0`.
    static func scAuthAdminShellCommand(
        verb: String,
        user: String,
        uid: uid_t,
        hashHex: String,
        preApproveExecutablePath: String? = nil,
    ) -> String {
        let scAuthCmd = "\(launchctlExecutablePath) asuser \(uid) \(scAuthExecutablePath) \(verb) -u \(user) -h \(hashHex.uppercased())"
        if verb == "pair", let exec = preApproveExecutablePath, !exec.isEmpty {
            // MAC-16: the card is out while macOS shows the admin prompt, so the
            // prompt takes the password. `sc_auth pair` needs the card, so the
            // shell adds it after the prompt, as the user, and removes it again
            // whatever sc_auth answers (UNLOCK-26), then exits with sc_auth's status.
            let singleQuoted = "'" + exec.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let asUser = "\(launchctlExecutablePath) asuser \(uid) /usr/bin/su \(user) -c"
            return "\(asUser) \"\(singleQuoted) --card-on && \(singleQuoted) --ensure-agent-approval\" && \(scAuthCmd); "
                + "rc=$?; \(asUser) \"\(singleQuoted) --card-off\"; exit $rc"
        }
        return scAuthCmd
    }

    /// Distributed notifications between WatchUnlockAgent and WatchUnlock.app (same user session).
    static let unlockedByWatchNotification = Notification.Name("io.github.marcoslor.watchunlock.unlockedByWatch")
    static let agentStateChangedNotification = Notification.Name("io.github.marcoslor.watchunlock.agentStateChanged")
    static let agentCommandNotification = Notification.Name("io.github.marcoslor.watchunlock.agentCommand")
    /// Agent → window process: show Setup or Settings and come to the front (MAC-21).
    static let showWindowNotification = Notification.Name("io.github.marcoslor.watchunlock.showWindow")
}
