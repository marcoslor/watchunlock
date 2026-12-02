import Foundation

// K2 proof for MAC-11, MAC-12, MAC-13, MAC-18 and UNLOCK-23: where the app and the agent keep their
// files, what the agent does when it can't read its mode file, and when the
// app re-registers the agent and how it launches it.
// No keys, no XPC, no devices. Writes only under $TMPDIR.

var passed = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        passed += 1
        print("ok - " + label)
    } else {
        FileHandle.standardError.write("FAIL: \(label)\n".data(using: .utf8)!)
        exit(1)
    }
}

// MARK: - MAC-11: storage outside the app-group container

let realHome = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir), isDirectory: true)
let expected = realHome
    .appendingPathComponent("Library/Application Support", isDirectory: true)
    .appendingPathComponent(TokenConstants.storageDirectoryName, isDirectory: true)

let dir = try KeyStore.storageDirectory()
check(!dir.path.contains("/Library/Group Containers/"),
      "MAC-11: storage is not in an app-group container (got \(dir.path))")
check(dir.standardizedFileURL.path == expected.standardizedFileURL.path,
      "MAC-11: storage is ~/Library/Application Support/\(TokenConstants.storageDirectoryName)")

// MARK: - UNLOCK-23: the mode file fails closed

let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    .appendingPathComponent("wu-storage-check-\(getpid())", isDirectory: true)
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
let modeURL = tmp.appendingPathComponent(TokenConstants.agentModeFileName)

func writeMode(_ s: String) throws {
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: modeURL.path)
    try s.write(to: modeURL, atomically: false, encoding: .utf8)
}

check(KeyStore.agentMode(in: tmp) == .local, "UNLOCK-23: no mode file means local")
try writeMode("watch\n")
check(KeyStore.agentMode(in: tmp) == .watch, "UNLOCK-23: \"watch\" means watch")
try writeMode("local")
check(KeyStore.agentMode(in: tmp) == .local, "UNLOCK-23: \"local\" means local")
try writeMode("wat")
check(KeyStore.agentMode(in: tmp) == .unreadable, "UNLOCK-23: unknown content is refused, not local")
try writeMode("watch")
try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: modeURL.path)
check(KeyStore.agentMode(in: tmp) == .unreadable, "UNLOCK-23: a mode file that can't be read is refused, not local")
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: modeURL.path)

// MARK: - MAC-12: re-register the agent when its code hash changed

typealias R = AgentRegistrationRecord
check(!R.needsRefresh(registered: false, recorded: nil, current: "aa"),
      "MAC-12: an agent that isn't registered is left alone")
check(!R.needsRefresh(registered: true, recorded: "aa", current: nil),
      "MAC-12: an unreadable code hash changes nothing")
check(!R.needsRefresh(registered: true, recorded: "aa", current: "aa"),
      "MAC-12: the same code hash keeps the registration")
check(R.needsRefresh(registered: true, recorded: "aa", current: "bb"),
      "MAC-12: a new code hash re-registers")
check(R.needsRefresh(registered: true, recorded: nil, current: "bb"),
      "MAC-12: no record (installs from before MAC-12) re-registers once")

check(R.recorded(in: tmp) == nil, "MAC-12: no record file reads as nil")
R.record("0123abcd", in: tmp)
check(R.recorded(in: tmp) == "0123abcd", "MAC-12: the record round-trips")

let selfHash = R.codeHash(of: URL(fileURLWithPath: CommandLine.arguments[0]))
check(selfHash?.count == 40 && selfHash?.allSatisfy(\.isHexDigit) == true,
      "MAC-12: a signed binary's code hash is 40 hex digits")
check(selfHash == R.codeHash(of: URL(fileURLWithPath: CommandLine.arguments[0])),
      "MAC-12: the code hash is stable")
check(R.codeHash(of: tmp.appendingPathComponent("missing")) == nil,
      "MAC-12: a missing agent has no code hash")

// MARK: - MAC-13: builds without a Team ID run the agent as a user LaunchAgent

typealias L = AgentLaunchPolicy
check(L.method(teamID: nil) == .userLaunchAgent, "MAC-13: no Team ID uses a user LaunchAgent")
check(L.method(teamID: "") == .userLaunchAgent, "MAC-13: an empty Team ID uses a user LaunchAgent")
check(L.method(teamID: "ABCDE12345") == .smAppService, "MAC-13: a Team ID uses SMAppService")
check(L.teamID(of: URL(fileURLWithPath: CommandLine.arguments[0])) == nil,
      "MAC-13: an ad hoc or self-signed binary has no Team ID")

let plistURL = L.userLaunchAgentURL()
check(plistURL.path == realHome.appendingPathComponent("Library/LaunchAgents/io.github.marcoslor.watchunlock.agent.plist").path,
      "MAC-13: the plist is ~/Library/LaunchAgents/io.github.marcoslor.watchunlock.agent.plist")
let exe = "/Applications/WatchUnlock.app/Contents/MacOS/WatchUnlock"
let plist = L.userLaunchAgentPlist(agentExecutable: exe)
check(plist["Label"] as? String == L.label, "MAC-13: plist label")
check(plist["ProgramArguments"] as? [String] == [exe, "--agent"],
      "MAC-13, MAC-21: plist runs the app's own executable as the agent")
check((plist["MachServices"] as? [String: Bool])?[TokenConstants.agentMachServiceName] == true,
      "MAC-13: plist publishes the agent's Mach service")
check(plist["RunAtLoad"] as? Bool == true && plist["KeepAlive"] as? Bool == true,
      "MAC-13: plist keeps the agent running")
check(plist["LimitLoadToSessionType"] as? String == "Aqua", "MAC-13: plist loads in the GUI session only")

let printRunning = """
gui/501/io.github.marcoslor.watchunlock.agent = {
\tactive count = 1
\tpath = \(plistURL.path)
\tstate = running
"""
let printOther = printRunning.replacingOccurrences(of: plistURL.path, with: "(submitted by smd.337)")
let printSpawn = printRunning.replacingOccurrences(of: "state = running", with: "state = spawn scheduled")
check(L.isUserAgentRunning(launchctlPrint: printRunning, plistPath: plistURL.path),
      "MAC-13: a running job from our plist counts as running")
check(!L.isUserAgentRunning(launchctlPrint: printOther, plistPath: plistURL.path),
      "MAC-13: a job submitted by SMAppService does not count")
check(!L.isUserAgentRunning(launchctlPrint: printSpawn, plistPath: plistURL.path),
      "MAC-13: a job that can't spawn does not count")
check(!L.isUserAgentRunning(launchctlPrint: "", plistPath: plistURL.path),
      "MAC-13: no job does not count")

// MAC-13: our own user job shares the SMAppService plist's label, so SMAppService
// reports it as enabled. Unregistering then makes smd boot out the running agent
// (2026-12-02: Open System Settings restarted the agent and its Accessibility
// prompt was lost). Only a job SMAppService submitted is dropped.
check(!L.shouldDropSMAppService(registered: true, launchctlPrint: printRunning, plistPath: plistURL.path),
      "MAC-13: our own running user job is never unregistered through SMAppService")
check(!L.shouldDropSMAppService(registered: true, launchctlPrint: printSpawn, plistPath: plistURL.path),
      "MAC-13: our own user job is kept even while it isn't running")
check(L.shouldDropSMAppService(registered: true, launchctlPrint: printOther, plistPath: plistURL.path),
      "MAC-13: a job SMAppService submitted is dropped")
check(L.shouldDropSMAppService(registered: true, launchctlPrint: "", plistPath: plistURL.path),
      "MAC-13: an SMAppService registration with no job loaded is dropped")
check(!L.shouldDropSMAppService(registered: false, launchctlPrint: printOther, plistPath: plistURL.path),
      "MAC-13: nothing to drop without an SMAppService registration")

// MARK: - MAC-18: only the launchd job serves; a copy opened any other way steps aside

check(L.shouldServe(environment: ["XPC_SERVICE_NAME": "io.github.marcoslor.watchunlock.agent"]),
      "MAC-18: the launchd job (our label) serves")
check(!L.shouldServe(environment: ["XPC_SERVICE_NAME": "application.io.github.marcoslor.watchunlock.agent.61021072.61021077"]),
      "MAC-18: a copy opened by LaunchServices (Finder, Spotlight) does not serve")
check(!L.shouldServe(environment: ["XPC_SERVICE_NAME": "0"]),
      "MAC-18: a copy run from Terminal does not serve")
check(!L.shouldServe(environment: [:]),
      "MAC-18: a copy with no launchd job does not serve")

check(L.shouldOpenApp(environment: ["XPC_SERVICE_NAME": "application.io.github.marcoslor.watchunlock.agent.61021072.61021077"]),
      "MAC-18: a copy opened by LaunchServices opens the app")
check(!L.shouldOpenApp(environment: ["XPC_SERVICE_NAME": "com.example.old-agent-label"]),
      "MAC-18: a copy started by another launchd job (an old install's label) quits quietly, so KeepAlive can't reopen the app every 10 s")
check(!L.shouldOpenApp(environment: ["XPC_SERVICE_NAME": "io.github.marcoslor.watchunlock.agent"]),
      "MAC-18: the real agent never opens the app")

// MARK: - MAC-20: a translocated copy installs nothing; card commands leave the agent's job alone

let translocated = "/private/var/folders/98/x/T/AppTranslocation/ED75D497-C02F-4740-83DD-F87F73E7261C/d/WatchUnlock.app"
check(L.isTranslocated(bundlePath: translocated),
      "MAC-20: a copy macOS runs from AppTranslocation counts as translocated")
check(L.isTranslocated(bundlePath: translocated.replacingOccurrences(of: "/private/var/", with: "/var/")),
      "MAC-20: the /var spelling of a translocated copy counts too")
check(!L.isTranslocated(bundlePath: "/Applications/WatchUnlock.app"),
      "MAC-20: /Applications is not translocated")
check(!L.isTranslocated(bundlePath: "/Users/someone/Downloads/WatchUnlock.app"),
      "MAC-20: a plain folder is not translocated")
check(L.canonicalPath("/var/tmp") == L.canonicalPath("/private/var/tmp") && L.canonicalPath("/var/tmp") == "/private/var/tmp",
      "MAC-20: /var and /private/var give one plist path, so the agent's job is not rewritten back and forth")

let appExe = "/Applications/WatchUnlock.app/Contents/MacOS/WatchUnlock"
check(L.refreshesAgent(arguments: [appExe]), "MAC-20: opening the app refreshes the agent's job")
check(L.refreshesAgent(arguments: [appExe, "-psn_0_123"]), "MAC-20: a LaunchServices open refreshes the agent's job")
check(L.refreshesAgent(arguments: [appExe, "--refresh-agent"]), "MAC-20: --refresh-agent refreshes the agent's job")
for mode in ["--card-on", "--card-off", "--card-status", "--ensure-registered", "--self-test-ctk",
             "--ensure-agent-approval", "--reset-local"] {
    check(!L.refreshesAgent(arguments: [appExe, mode]),
          "MAC-20: \(mode) leaves the agent's job alone (the agent runs card commands mid-unlock)")
}

let staleRecorded = translocated + "/Contents/MacOS/WatchUnlock"
check(L.hostAppExecutable(ownBundleIdentifier: TokenConstants.macAppBundleID, ownExecutable: appExe,
                          recorded: staleRecorded, isExecutable: { _ in true }) == appExe,
      "MAC-21: the agent runs card commands with its own executable, which is the app's, not a recorded path that went stale")
// MAC-23: the agent stays out of LaunchServices, so it can't list running
// apps; the window process holds a lock file instead, and the agent shows the
// unlock toast only when nobody holds it.
let presenceURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wu-window-\(getpid()).lock")
try? FileManager.default.removeItem(at: presenceURL)
check(!WindowProcessPresence.isRunning(lockURL: presenceURL),
      "MAC-23: no window process when the lock file doesn't exist")
let held = WindowProcessPresence.claim(lockURL: presenceURL)
check(held != nil, "MAC-23: the window process claims the lock")
check(WindowProcessPresence.isRunning(lockURL: presenceURL),
      "MAC-23: the agent sees the window process while it holds the lock")
check(WindowProcessPresence.claim(lockURL: presenceURL) == nil,
      "MAC-23: a second window process doesn't take the lock from the first")
if let held { close(held) }
check(!WindowProcessPresence.isRunning(lockURL: presenceURL),
      "MAC-23: the lock is free again once the window process is gone (its descriptor closed)")
try? FileManager.default.removeItem(at: presenceURL)

check(L.hostAppExecutable(ownBundleIdentifier: "io.github.marcoslor.watchunlock.agent", ownExecutable: "/tmp/build/WatchUnlockAgent",
                          recorded: appExe, isExecutable: { $0 == appExe }) == appExe,
      "MAC-20: a standalone dev agent falls back to the recorded app path")
check(L.hostAppExecutable(ownBundleIdentifier: "io.github.marcoslor.watchunlock.agent", ownExecutable: "/tmp/build/WatchUnlockAgent",
                          recorded: staleRecorded, isExecutable: { _ in true }) == nil,
      "MAC-20: a recorded translocated path is never used")
check(L.hostAppExecutable(ownBundleIdentifier: "io.github.marcoslor.watchunlock.agent", ownExecutable: "/tmp/build/WatchUnlockAgent",
                          recorded: nil, isExecutable: { _ in false }) == nil,
      "MAC-20: no runnable app gives nil (card:no-app-path)")
check(!L.refreshesAgent(arguments: [appExe, "--agent"]),
      "MAC-21: the agent (the app's executable with --agent) never refreshes its own job")

// MAC-12: an update replaces the agent's executable under the running agent. The
// old process can no longer be validated (the token refuses it, XPC 4102, and
// Accessibility can't be granted to it), so the agent quits and launchd starts
// the new binary (2026-12-02).
let exeFile = tmp.appendingPathComponent("agent-exe")
try? Data("v1".utf8).write(to: exeFile)
let started = L.executableIdentity(atPath: exeFile.path)
check(started != nil, "MAC-12: the agent reads its executable's identity at start")
check(!L.agentBinaryReplaced(startedWith: started, now: L.executableIdentity(atPath: exeFile.path)),
      "MAC-12: an untouched executable keeps the agent running")
let staged = tmp.appendingPathComponent("agent-exe.new")
try? Data("v1".utf8).write(to: staged)
_ = rename(staged.path, exeFile.path)
check(L.agentBinaryReplaced(startedWith: started, now: L.executableIdentity(atPath: exeFile.path)),
      "MAC-12: an executable replaced by an update (same bytes, new file) makes the agent quit")
try? FileManager.default.removeItem(at: exeFile)
check(L.agentBinaryReplaced(startedWith: started, now: L.executableIdentity(atPath: exeFile.path)),
      "MAC-12: a removed executable makes the agent quit")
check(!L.agentBinaryReplaced(startedWith: nil, now: nil),
      "MAC-12: an agent that couldn't read its identity at start keeps running")

print("StorageCheck: PASS (" + String(passed) + " checks)")
