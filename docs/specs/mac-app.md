# Mac app

Prefix: `MAC`. Owner docs: [UX.md §5](../UX.md), [DESIGN.md §1](../DESIGN.md). Last reviewed: 2026-12-02. Nothing here is built yet: the spike is a set of command-line tools (`smartcard-poc/`).

## Purpose

`WatchUnlock.app` is what a person installs on the Mac. It walks them through setup once. After that it is a menu bar item and a Settings window, and it bundles the agent and the card. Most people open it twice: once to set up, and once to change Range.

## User stories

| ID | Priority | Story |
|---|---|---|
| MAC-S1 | P1 | As a new user, I want one guided setup that ends with a working unlock, so that I don't need the docs. |
| MAC-S2 | P1 | As a person, I want to turn Unlock with Watch off and on in one click. |
| MAC-S3 | P2 | As a person, I want to see at a glance whether my watch is ready. |
| MAC-S4 | P1 | As a person leaving WatchUnlock, I want Reset to put my login back as it was, so I can move the app to the Trash. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| MAC-1 | WHILE the app is setting up, THE menu bar item SHALL not show (MAC-22). WHILE it is ready, the item SHALL show unless the person hid it ("Show in menu bar", on by default). WHILE it is shown, it SHALL show the watch's state: Ready, Not nearby, Paused or Needs attention. The glyph differs for each, and the menu's first line names the watch and its state. WHILE anything in MAC-7 is true, the item SHALL show even when hidden, and SHALL go away within 1 s of the last one being fixed. | K2: `MacAppStateCheck` (`MenuBarState`); `WatchUnlockApp` + `WatchUnlockModel` built; on-device UI run pending |
| MAC-2 | WHEN the person turns off Unlock with Watch, THE agent SHALL stop asking and typing before the switch redraws. The card is out already, as it is between attempts, and an attempt in progress SHALL remove it (UNLOCK-26). | K2: `LockMachineCheck` + `MacAppStateCheck`; `WatchUnlockModel.setUnlockWithWatch` built; on-device run pending |
| MAC-3 | THE Settings window SHALL be one pane with the sections listed in UX.md §5: status with the Unlock with Watch switch, Needs attention (only while MAC-7 has a reason), Watch, the message and menu bar switches, and Troubleshooting. WHILE Show in menu bar is off, it SHALL say "You can always open these settings by opening WatchUnlock again." | `SettingsView.swift` built; on-device UI run pending |
| MAC-4 | WHEN the app opens with no paired watch, THE app SHALL open the setup window at its first unfinished step (UX.md §5). Each step SHALL be resumable after a quit. | K2: `MacAppStateCheck` (`SetupStepMachine`); `WatchUnlockApp` + `SetupWindowView` built; on-device UI run pending |
| MAC-5 | WHEN the Allow typing step is shown, THE app SHALL open System Settings at Accessibility on **Open System Settings**, and SHALL go to the next step within 1 s of access being granted. IF access is later revoked, THEN the menu bar SHALL show Needs attention, and the menu SHALL gain **Allow Typing…**. | K2: `MacAppStateCheck` (`SetupStepMachine`, `MenuBarState`); `LockWatcher.pollAccessibility` + `WatchUnlockModel` built; on-device run pending |
| MAC-6 | WHEN the person confirms **Reset WatchUnlock…** (called Uninstall before 2026-12-02: the app stays installed, so it is a reset), THE app SHALL first remove the `sc_auth` pairing (one admin prompt, MAC-16). Only after that succeeds SHALL it remove the agent, the login item, the session key, the certificates, its storage folder and its settings, go back to setting up at Welcome (MAC-22), and say there "WatchUnlock was reset. To uninstall it, move it to the Trash, and remove WatchUnlock from your watch." IF the admin prompt is cancelled or fails, THEN nothing SHALL be removed and the app SHALL say so (MAC-17). | K2: `MacAppStateCheck` (`MaintenanceMachine`); `WatchUnlockModel.resetApp` + `SettingsView` built; maintainer run pending |
| MAC-7 | THE menu bar SHALL show Needs attention while any of these is true:<br>• Accessibility is off;<br>• the watch's certificates are missing, so the agent can't add the card for an attempt;<br>• the `sc_auth` pairing is missing.<br>The card not being registered is the normal state between attempts (UNLOCK-26) and is never a reason. **Repair…** puts back a missing `sc_auth` pairing and leaves the card out; missing certificates need a new pairing.<br>• the watch rejected authentication as unpaired (watch app removed or reset, UX.md §6);<br>• the watch has been unreachable for more than 24 hours. | K2: `MacAppStateCheck` (`MenuBarState`); `WatchUnlockModel` built; on-device run pending |
| MAC-8 | WHEN the person quits the app, THE menu bar item SHALL close and unlocking SHALL keep working. WHEN the app is opened again, it SHALL show Settings while ready and setup, at the step it left, while setting up (MAC-22). | `WatchUnlockApp` + the agent (`WatchUnlock --agent`, MAC-21) built (a user LaunchAgent without a Team ID, MAC-13; `SMAppService` with one, MAC-12); on-device run pending |
| MAC-9 | WHEN the Try it step sees an unlock with an approved attempt, THE step SHALL show "You're set". **Skip** SHALL end setup without it. | K2: `MacAppStateCheck` (`SetupStepMachine`); `SetupWindowView` built; on-device run pending |
| MAC-10 | THE app SHALL be signed with one stable certificate across builds, so that Accessibility and Bluetooth access survive updates. | spike: held on this Mac with `WatchUnlock Local Signing` (`macos/build.sh` signs all 3 bundles); untested on a second Mac |
| MAC-11 | THE app and the agent SHALL keep their files in `~/Library/Application Support/WatchUnlock`, never in the app-group container, so that they can read them with SIP on. (With SIP on, macOS denies a build whose app group isn't validated by a provisioning profile or a Team ID every read and write in its app-group container, while `containerURL` still returns the path.) | K2: `StorageCheck`; on-device 2026-12-01: with SIP on, the kernel denied the agent `agent-mode.txt` and every unlock failed |
| MAC-12 | WHEN the app starts WHILE it has a Team ID and the agent is registered with `SMAppService`, and the installed agent's code hash differs from the one the app last registered, THE app SHALL unregister and register the agent again and record the new hash. (For a build without a Team ID, macOS pins the agent's launch to the registered code hash, so an updated agent otherwise never starts.) `WatchUnlock --refresh-agent` does the same unconditionally and exits. WHEN an update replaces the agent's executable under the running agent, THE agent SHALL quit within 5 s so launchd starts the new one (2026-12-02: the old process kept running the deleted binary; the token refused it with XPC 4102 and Accessibility could not be granted to it). | K2: `StorageCheck` (`AgentRegistrationRecord`); on-device 2026-12-01: after a reinstall, launchd refused the new agent with a Launch Constraint Violation; K2: `StorageCheck` (`AgentLaunchPolicy.agentBinaryReplaced`) |
| MAC-13 | WHILE the app's signature has no Team ID, THE app SHALL run the agent as a user LaunchAgent (`~/Library/LaunchAgents/io.github.marcoslor.watchunlock.agent.plist`) and SHALL keep no `SMAppService` registration for it, removing one left by an earlier install when it starts. Reset SHALL remove the plist (MAC-6). (With SIP on, AMFI rejects a self-signed chain, so the launch constraint `SMAppService` records for such a build matches nothing, and launchd never starts the agent, even after it is registered again.) It SHALL unregister an SMAppService registration only when the loaded job is not its own plist's: the job shares the bundled plist's label, so SMAppService reports it as enabled, and unregistering makes smd stop the running agent (2026-12-02: Open System Settings restarted the agent and its Accessibility prompt was lost). Setup SHALL ask the agent for the Accessibility prompt only once it answers a ping. | K2: `StorageCheck` (`AgentLaunchPolicy`); on-device 2026-12-01: the re-registered SMAppService job failed with a Launch Constraint Violation, and the same agent ran as a user LaunchAgent; K2: `StorageCheck` (`AgentLaunchPolicy.shouldDropSMAppService`) |
| MAC-14 | WHEN the agent starts, and WHEN it is told a new pairing exists, THE agent SHALL read the session keys at once, so that any keychain prompt shows while the person is at the desktop, never first at the lock screen. It SHALL log `session-key:loaded` or `session-key:unreadable`. THE app SHALL never read the keys: it SHALL check only that a pairing is stored, from the keychain item's attributes, which shows no prompt (R-KEY-3; 2026-12-02, the app's refresh read the keys and asked for the login password dozens of times after a rebuild). | `WatchRemoteSigner.preloadKey` + `LockWatcher.start` built; on-device 2026-12-02: `session-key:loaded` at agent start after the prompt; R-KEY-3 in `scripts/check-rules.sh` (`WatchSessionKey.isStored`) |
| MAC-15 | WHILE the app is ready (MAC-22), THE app SHALL be a login item, so the menu bar item can appear for Needs attention (MAC-7); WHILE it is setting up, it SHALL not be one. Settings SHALL offer no switch for it. Reset SHALL remove it (MAC-6). | `WatchUnlockModel.reconcileStartupAndSetupState` built; on-device run pending |
| MAC-16 | THE app SHALL take the card out (unregister it and record it as not wanted, so the agent's repair-on-lock leaves it out) before every admin prompt it opens: Repair, Remove Watch, Reset and setup's Link to your login. `sc_auth pair` needs the card, so the admin shell SHALL add it only after the prompt, for the pair itself, and remove it again whatever `sc_auth` answers. WHEN the app starts or opens its setup or Settings window WHILE the screen is not locked, it SHALL take out a card left registered. (A registered card makes admin prompts and `sudo` ask for its PIN and refuse the password; 2026-12-02, the app's own Remove Watch.) | K2: `MacAppStateCheck` (`MaintenanceMachine`, `LoginLinkMachine`, the admin pair command); `SystemBridge.removeCard` + `runScAuthAdmin` built; maintainer run pending |
| MAC-17 | WHEN the person confirms Remove Watch, THE app SHALL first remove the `sc_auth` pairing (one admin prompt, MAC-16), and only after it succeeds turn typing off and delete the session key, the watch's name, the counters, the certificates and the login key hash. IF the admin prompt is cancelled or fails, THEN nothing local SHALL change, and Settings SHALL say "Remove Watch cancelled. Nothing was removed." or the error followed by "Nothing was removed." IF no `sc_auth` pairing for the watch's key exists, THEN no prompt SHALL open. The key's hash SHALL come from the saved certificate when `login-key-hash.txt` is gone. | K2: `MacAppStateCheck` (`MaintenanceMachine`: every state × event); `WatchUnlockModel.removeWatch` built; maintainer run pending |
| MAC-18 | THE agent SHALL serve (watch link, card, typing, XPC) only when its own launchd job started it (`XPC_SERVICE_NAME` is the job's label). (Since MAC-21 the agent is `WatchUnlock --agent`; opening the app without `--agent` shows the app, so this applies to the standalone dev agent and to a stray `--agent` launch.) WHEN LaunchServices starts it (Finder, Spotlight, a double-click), it SHALL open WatchUnlock.app and quit; started any other way (Terminal, another launchd job such as an old install's label), it SHALL quit without opening anything, so KeepAlive can't reopen the app every 10 s. (2026-12-02: a second copy opened through LaunchServices ran beside the launchd agent; the watch refused one as `auth:replay`, and both added and removed the card and typed.) | K2: `StorageCheck` (`AgentLaunchPolicy.shouldServe`); on-device 2026-12-02: `open WatchUnlockAgent.app` opened WatchUnlock and left only the launchd agent running |
| MAC-19 | THE setup window SHALL show one step at a time, like a setup assistant: a step indicator reading "Step N of 6" (no number on You're set, which reads "Setup complete"), the step's symbol, its title and its one line from UX.md §5, then what the step needs. THE step's one primary action SHALL sit at the bottom trailing edge as the default button (CONV-MAC-02), and Back (or, once Pair succeeded, **Remove Watch…**) at the bottom leading edge. Waits SHALL show a spinner, and failures stay on their step with their message (PAIR-6, PAIR-10). THE window SHALL follow Dark Mode, Increase Contrast, Reduce Transparency and Reduce Motion, and every symbol SHALL be decorative or labelled for VoiceOver. | K2: `MacAppStateCheck` (`SetupStepMachine.Step`: numbering and copy); `SetupFlowView` built; offscreen renders of every step, light and dark (`macos/Tests/render-setup.sh`); on-device UI run pending |
| MAC-20 | WHILE macOS runs the app from an App Translocation copy (a quarantined app that wasn't moved by Finder, or one opened from the disk image), THE setup window SHALL show only "Move WatchUnlock to Applications", the three steps to fix it, and **Quit WatchUnlock**; THE app SHALL install no agent job from that copy. THE agent job's path SHALL be written in one canonical spelling. ONLY opening the app or `--refresh-agent` SHALL refresh the agent job; the card commands the agent runs mid-unlock SHALL leave it alone. THE agent SHALL run card commands with the app it is bundled in, and never with a recorded translocated path. (2026-12-02: from a translocated copy, ctkd couldn't reach the token extension, `sc_auth pair` found no card and setup said "error 255", and each card command restarted the agent; the agent kept running the old translocated build for card commands, which swapped its job for an unpinned agent.) | K2: `StorageCheck` (`AgentLaunchPolicy.isTranslocated`, `canonicalPath`, `refreshesAgent`, `hostAppExecutable`); `SetupFlowView` render `0-translocated`; on-device run pending |
| MAC-21 | THE agent SHALL be the app's own executable, run by launchd as `WatchUnlock --agent`; THE app SHALL bundle no separate helper program (no `Contents/Helpers`). THE launchd job SHALL run `[<app executable>, "--agent"]`. WHILE no window process runs, THE agent SHALL show the unlock toast through a short-lived `WatchUnlock --toast`. Setup's typing step SHALL name "WatchUnlock" as the one Accessibility entry to turn on. (2026-12-02: macOS 26 didn't add the bundled `WatchUnlockAgent` to the Accessibility list when it asked, `phase=notEntitled`, and the only way to add it was **+** and a hidden helper path. Later that day: once registered, the agent left `open` unanswered, error -600, and no window appeared; see MAC-23.) | K2: `StorageCheck` (`userLaunchAgentPlist`, `refreshesAgent`, `hostAppExecutable`), `XPCPolicyCheck` (app identifier and `agentBundleURL`), `MacE2ECheck` (E2E-31 `BundleProgram`, E2E-32 no `Contents/Helpers`); on-device run pending |
| MAC-22 | THE app SHALL be in one of two modes, derived from the setup machine: **setting up** until Try it succeeds or is skipped, and **ready** from You're set on, with a watch paired. Every surface SHALL follow the mode. WHILE setting up: no menu bar item, no Settings (app menu, ⌘,), opening the app shows setup at the step it left, closing the setup window quits the app, and the app is no login item. WHILE ready: the menu bar item (MAC-1), Settings, opening the app shows Settings, closing windows keeps it running, and it is a login item (MAC-15). Remove Watch SHALL go back to setting up at Pair, and Reset at Welcome (MAC-6); either closes Settings and opens setup. Something breaking while ready (MAC-7) SHALL keep the app ready and show the fix. (2026-12-02: after Uninstall, setup showed Step 1 while the menu bar item said "Watch: Ready" with Unlock with Watch on.) | K2: `MacAppStateCheck` (`AppMode`, `surfaces`, the transitions); `SetupFlowView` renders `1b-welcome-after-reset`, `7-done`; on-device run pending |
| MAC-23 | THE agent SHALL run a plain run loop and SHALL never become an AppKit app (no `NSApplication`, activation policy, app delegate or window; R-AGENT-1). THE agent SHALL opt out of LaunchServices before anything else, so that opening WatchUnlock (double-click, Spotlight, the Dock) starts or shows the window process, never the agent. THE window process SHALL hold `window-process.lock` (an exclusive `flock`) while it runs, and THE agent SHALL use it, not a list of running apps, to decide whether to show the unlock toast. (2026-12-02: running the agent as an `NSApplication` to answer "open" made bluetoothd treat it as an app in the background, `DMN:0 FG:0`; its scans got 0 advertisements, so it never found the watch: Link to Login said "Could not reach your watch", and unlocking would have failed too. The agent before that change scanned as a daemon, `DMN:1`, and found the watch every time.) | K2: `scripts/check-rules.sh` R-AGENT-1 (`scripts/test-check-rules.sh`), `StorageCheck` (`WindowProcessPresence`); probe 2026-12-02: with the opt-out, `open` started the window process; on-device run pending |

## States and events

The setup window steps through **Welcome**, **Watch app**, **Pair**, **Login link**, **Typing**, **Try it** and **Done**. Each step's event is its own success. Back is allowed until Pair succeeds. A failure stays on its step with its message (PAIR-6, PAIR-10, MAC-5).

The menu bar state is derived, not stored. In priority order: Needs attention (MAC-7), Paused (watch `gate:paused` or the switch is off), Not nearby (the last attempt couldn't reach the watch), Ready.

Troubleshooting is `MaintenanceMachine`, a pure `(state, event) -> (state, actions)` (MAC-6, -7, -16, -17). Every start takes the card out first. "Linked" means the watch's key hash is known and `sc_auth list` shows it.

| State \ Event | start Repair | start Remove Watch | start Reset | admin succeeded | admin cancelled | admin failed | clear |
|---|---|---|---|---|---|---|---|
| Idle or Finished | no certificates → Finished (pair again); linked → Finished (repaired); else → Waiting: `sc_auth pair` | linked → Waiting: `sc_auth unpair`; else → Finished: delete the watch's state | linked → Waiting: `sc_auth unpair`; else → Finished: delete everything | ignored | ignored | ignored | → Idle |
| Waiting (Repair) | ignored | ignored | ignored | → Finished (repaired) | → Finished: "Repair cancelled. Nothing was changed." | → Finished: the error, "Nothing was changed." | → Idle |
| Waiting (Remove Watch) | ignored | ignored | ignored | → Finished: delete the watch's state | → Finished: "Remove Watch cancelled. Nothing was removed." | → Finished: the error, "Nothing was removed." | → Idle |
| Waiting (Reset) | ignored | ignored | ignored | → Finished: delete everything, setup at Welcome, "WatchUnlock was reset. To uninstall it, move it to the Trash, and remove WatchUnlock from your watch." | → Finished: "Reset cancelled. Nothing was removed." | → Finished: the error, "Nothing was removed." | → Idle |

## Watch states and device count

| Watch state | Menu bar |
|---|---|
| ready | Ready |
| unreachable or out of range at the last attempt | Not nearby |
| paused, or Unlock with Watch off | Paused |
| off the wrist, locked, bedtime, theater, battery saver | Ready: the Mac only learns these at an attempt, and they are the watch's to show (WATCH-1) |
| not paired | the setup window opens (MAC-4) |

With 0 watches, the setup window opens. With 1 watch, as above.

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01 | applies: ⌘, opens Settings, ⌘W closes it, ⌘Q quits (MAC-8) |
| CONV-MAC-02 | applies: the setup window's default button is the step's primary action |
| CONV-MAC-03 | applies: MAC-1, MAC-8 |
| CONV-MAC-04 | applies: one Settings window and one setup window |
| CONV-MAC-05 | applies: MAC-8 while ready; while setting up, closing the setup window quits (MAC-22) |
| CONV-MAC-06…08, -10 | applies: DESIGN.md §1 |
| CONV-MAC-09 | applies: PAIR-1, PAIR-9, MAC-5 |
| CONV-WEAR-* | n/a: Mac only |
| CONV-WU-01 | applies: "Watch states and device count" |
| CONV-WU-02 | applies: "Watch states and device count" |
| CONV-WU-03 | n/a |
| CONV-WU-04 | applies: Settings has no gate settings |
| CONV-WU-05 | applies |
| CONV-WU-06 | applies: UX.md §7 |
| CONV-WU-07 | applies: the setup steps |
| CONV-WU-08 | applies: Remove Watch…, Reset WatchUnlock…, Allow Typing… |
| CONV-WU-09 | applies: the switch; Reset (MAC-6); Remove Watch (MAC-17) |
| CONV-WU-10 | n/a |

## Non-goals

- A Dock icon or a main window beyond setup and Settings.
- An activity log, an "away" alert or a lock-screen overlay (beyond-v0.md).
- Notarization: the app ships without it (docs/design/beyond-v0.md, "Shipping without notarization").

## Open questions

- [NEEDS CLARIFICATION] MAC-1: the item appearing by itself for Needs attention, even while hidden, is a proposal that follows from "hidden by default". Without it, a revoked Accessibility goes unseen until the next failed unlock.
- [NEEDS CLARIFICATION] MAC-8: should quitting leave unlocking on? Recommended: yes. The off switch is Unlock with Watch, as Apple's Auto Unlock is a setting, not an app.
