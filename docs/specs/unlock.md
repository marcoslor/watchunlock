# Lock-screen unlock

Prefix: `UNLOCK`. Owner docs: [UX.md §1–2](../UX.md), [ARCHITECTURE.md](../ARCHITECTURE.md), [PROTOCOL.md](../PROTOCOL.md). Last reviewed: 2026-12-02, against the spike (`smartcard-poc/`, protocol v4).

## Purpose

A person who has set up WatchUnlock touches their locked Mac while wearing their unlocked watch, and the Mac unlocks to the desktop with no password. A toast then names the watch that did it. This is the product. Every other surface exists to set it up, tune it or explain it.

## User stories

| ID | Priority | Story |
|---|---|---|
| UNLOCK-S1 | P1 | As a person wearing my unlocked watch, I want my locked Mac to unlock when I touch it, so that I don't type my password many times a day. |
| UNLOCK-S2 | P1 | As a person whose watch can't approve (off the wrist, locked, flat), I want my Mac to behave exactly as usual, so that I can always get in with Touch ID or my password. |
| UNLOCK-S3 | P1 | As a person away from my Mac, I want touching it to do nothing, so that someone at my desk can't get in. |
| UNLOCK-S4 | P2 | As a person who just got unlocked, I want to see which watch did it, so that I know it was WatchUnlock and not something else. |
| UNLOCK-S5 | P2 | As a person who notices an unlock I didn't expect, I want my watch to have tapped, so that I can tell it happened. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| UNLOCK-1 | WHEN the person presses a key, touches or clicks the trackpad, moves the mouse or opens the lid WHILE the Mac is locked and Unlock with Watch is on, THE agent SHALL send an approval request to the paired watch within 100 ms of the input. | lock-screen run 2026-11-16 (key, trackpad, lid; timing not logged): untested for the 100 ms bound |
| UNLOCK-2 | WHILE an attempt is in flight, THE agent SHALL start no second attempt. | K2: LockMachineCheck |
| UNLOCK-3 | WHEN an attempt ends without an unlock, THE agent SHALL start the next attempt only on input at least 2 s after it ended. | K2: LockMachineCheck |
| UNLOCK-4 | WHEN the watch approves, THE agent SHALL add the card and enter the PIN (UNLOCK-26, -27) no sooner than 0.9 s after the input that started the attempt. It SHALL do so only if, at that moment, the Mac is still locked and Unlock with Watch is still on. | lock-screen run 2026-11-16 (PIN typed at ~1.0 s) |
| UNLOCK-5 | IF the watch refuses, can't be reached in time (the Approving timer below), or reads below the range threshold (RANGE-2), THEN THE agent SHALL type nothing and SHALL leave the card out (UNLOCK-26), AND the lock screen SHALL accept Touch ID and the account password as if WatchUnlock were not installed. Because the card is absent outside an approved attempt, a stopped or broken agent leaves the plain password lock screen, and admin prompts and `sudo` keep taking the password. | Lock screen 2026-12-02: with `sc_auth` paired and the card removed, the lock screen shows "Touch ID or Password" and the password works; with the card registered, the lock screen, admin prompts and `sudo` asked for the card's PIN and refused the password (2026-12-01, -02), which is why the card is transient. K2: CardLifecycleCheck (a refused attempt never inserts the card). |
| UNLOCK-6 | THE token SHALL sign or agree a key only through the watch, and THE watch SHALL serve those requests only within 15 s of an approval (WATCH-3). A PIN typed by hand without an approval therefore unlocks nothing. | `WatchUnlockAgent` check 2026-11-16: 5/5 sign and 5/5 ECDH refused without an approval |
| UNLOCK-7 | WHEN the Mac unlocks within 7 s after the agent typed the PIN for an approved attempt, and the watch signed for that attempt (UNLOCK-28), THE Mac app SHALL show the toast "Your {watch} unlocked this Mac" once. | K2: LockMachineCheck (event) + `UnlockToastPanel.swift` built; on-device UI run pending |
| UNLOCK-8 | IF the Mac unlocks with no approved attempt in the previous 7 s (Touch ID, password), or after an attempt whose PIN the agent did not type, or after an attempt the watch did not sign for (UNLOCK-28), THEN THE Mac app SHALL show no toast. | K2: LockMachineCheck; `UnlockToastPanel.swift` built |
| UNLOCK-9 | THE toast SHALL:<br>• appear top centre on the screen with the menu bar, just under the menu bar, including over full-screen apps;<br>• fade in over 0.2 s, stay 2.5 s and fade out over 0.3 s;<br>• let clicks pass through and take no focus;<br>• never appear in Notification Center. | `UnlockToastPanel.swift` built; on-device visual run pending |
| UNLOCK-10 | WHEN the toast appears WHILE VoiceOver is on, THE Mac app SHALL announce the toast's sentence once. | `UnlockToastPanel.swift` built (`NSAccessibility.post`); VoiceOver run pending |
| UNLOCK-11 | WHILE "Show a message after unlocking" is off, THE Mac app SHALL show no toast. | `AgentStateStore.isShowToastEnabled()` + `SettingsView` built; on-device run pending |
| UNLOCK-12 | THE time from the input to the unlocked desktop SHALL be within `unlock_live_ms` with the link up and `unlock_cold_ms` with the link down (NFR.md). | lock-screen runs 2026-11-16: 1.7–3.0 s live, 4.6 s cold |
| UNLOCK-13 | WHEN the display wakes WHILE the Mac is locked, THE agent SHALL start connecting to the watch without asking for an approval. | K2: LockMachineCheck |
| UNLOCK-14 | WHEN the Mac unlocks, THE agent SHALL close the watch link within 3 s. WHILE the Mac is locked with no input for 30 s and no attempt in flight, THE agent SHALL close the link. | K2: LockMachineCheck |
| UNLOCK-15 | WHEN the watch approves, THE watch SHALL play the unlock haptic (DESIGN.md §2) and show and post nothing. | K1: `UnlockHapticTest` + `ApprovalWindowMachineTest`; on-device feel pick pending |
| UNLOCK-16 | WHILE the Mac is unlocked, THE agent SHALL never type, and SHALL never send an approval request. | K2: LockMachineCheck |
| UNLOCK-17 | THE agent SHALL log each attempt as one line: the outcome, the refusal reason code, the RSSI and the durations, with no names (CONV-WU-05). | `LockWatcher.swift` built (`rssi=` logged); `scripts/check-rules.sh` R-PRIV-1 and R-KEY-2 pass; on-device log run pending |
| UNLOCK-18 | THE agent SHALL accept an XPC connection only from a process whose code signature has the token extension's identifier and, WHEN the agent's own signature has a certificate, the same leaf certificate as the agent's (`identifier "<token>" and certificate leaf = H"<sha1>"`). WHEN the agent is signed ad hoc, the caller SHALL instead have the exact code hash of the token built with it (`identifier "<token>" and cdhash H"<40 hex>"`), which the build writes into the app's Info.plist (the app is the agent, MAC-21) as `WatchUnlockTokenCDHash` before it signs the app, so the agent's own signature seals it. The agent reads the value only from its own validated signature. The agent enforces either with the connection's code-signing requirement, so a refused caller's messages never reach it. IF the agent has neither a certificate nor a pinned hash of exactly 40 hex digits, THEN it SHALL accept no connection and log `xpc:refused reason=agent-unsigned`. | K2: XPCPolicyCheck (both requirement strings, hex validation, the "neither" case); `macos/build.sh` and `scripts/build-dmg.sh` check the pin equals the appex's cdhash; on-device: maintainer |
| UNLOCK-19 | THE token extension SHALL talk to the agent only if the agent's code signature has the agent's identifier and, WHEN the token's own signature has a certificate, the same leaf certificate as the token's. WHEN the token is signed ad hoc, it SHALL first validate the static code of the agent, its own containing `WatchUnlock.app` (MAC-21; identifier `io.github.marcoslor.watchunlock` included), and check that the agent's sealed `WatchUnlockTokenCDHash` is the token's own code hash; it SHALL then require the agent's exact code hash on the connection (`identifier "<agent>" and cdhash H"<agent cdhash>"`). (The token is signed before the agent, so it can't carry the agent's hash; THREAT-MODEL.md "Ad hoc builds".) Otherwise every sign and key agreement fails: `xpc:token-unsigned` (certificate build whose requirement can't be built) or `xpc:agent-unverified` (ad hoc, logged as `agent=invalid` or `agent=mismatch`). | K2: XPCPolicyCheck (agent path, requirement choice, pin match); on-device: maintainer |
| UNLOCK-20 | THE agent's XPC interface SHALL offer only what the token needs: ping, the public keys, sign, decrypt and key agreement. No probe or test method SHALL be reachable over XPC. | K2: XPCPolicyCheck; on-device: maintainer |
| UNLOCK-21 | Each attempt SHALL carry an id. An approval, refusal or timeout for an attempt that is no longer the current one SHALL change nothing. | K2: LockMachineCheck |
| UNLOCK-22 | WHILE Unlock with Watch is off, input or a display wake at the lock screen SHALL do nothing: no connection and no approval request. | K2: LockMachineCheck |
| UNLOCK-24 | THE agent SHALL type the throwaway PIN only WHILE the session is locked AND the focused element is an enabled, empty secure text field owned by Apple's loginwindow (code requirement `anchor apple and identifier "com.apple.loginwindow"`) AND no command, control, option or shift key is held. It SHALL check this immediately before typing, SHALL never read the field's value, and IF any check fails or can't be read, THEN it SHALL type nothing and log `typing:refused reason=<code>`. Dry run logs the verdict as `target=`. | K2: `TypingTargetCheck`; `LockWatcher` built; lock-screen run: maintainer (does the "PIN" field report `AXSecureTextField` and a character count?) |
| UNLOCK-25 | WHEN loginwindow has switched to the PIN field (UNLOCK-27) AND focus is not on its secure field (2026-12-02: woken by the trackpad or Touch ID, focus sat on an `AXButton`), THE agent SHALL press x only, and only WHILE the session is locked, the focused element is owned by loginwindow, is not a text-entry element (text field, text area, combo box, search field, secure field) and no modifier is held. About 200 ms later it SHALL press Delete and then Return only IF focus is now loginwindow's enabled secure field holding exactly one character. Right before Return, on this path and on UNLOCK-27's, the focused element SHALL pass UNLOCK-24 (loginwindow's enabled, empty secure field), so Return never lands on a button. IF any check fails or can't be read, THEN it SHALL press nothing more and log `typing:refused reason=<code> step=<plan\|reveal\|submit>`. (Re-opened 2026-12-02; withdrawn earlier the same day with the permanent card.) | K2: `TypingTargetCheck` (`plan`, `revealVerdict`, `submitVerdict`, never Return onto a button); `LockWatcher` built; lock-screen run: maintainer (trackpad or Touch ID wake: does x reveal the field and land in it?) |
| UNLOCK-26 | The card SHALL be absent except during an approved attempt. THE agent SHALL add it (`WatchUnlock --card-on`) only WHEN an approved attempt reaches its type step (Settling → Typed) WHILE the Mac is locked and typing is on (never in a dry run). It SHALL remove it (`WatchUnlock --card-off`) WHEN the Mac unlocks, WHEN an attempt ends without an unlock (refused, timed out, switched off, PIN not typed), WHEN 7 s pass after typing with no unlock, and WHEN the agent starts. The 7 s covers SIGN and ECDH through the watch, each up to 3 s; removed earlier, loginwindow loses the token mid-sign (2026-12-02: removed 4.4 s after "sign via watch"). The `sc_auth` pairing is never touched. | K2: CardLifecycleCheck (every state × event); LockMachineCheck (random walk: the card never outlives its attempt); lock-screen run 2026-12-02 (maintainer) |
| UNLOCK-27 | After adding the card, THE agent SHALL poll about every 100 ms, for up to 3 s of wall-clock time (AX calls at the lock screen are slow: 30 polls took 4.1 s on 2026-12-02), until loginwindow switches to the PIN field. It SHALL find loginwindow's secure field by walking loginwindow's windows (breadth first, at most 12 levels and 400 elements), not through focus, and the field has switched WHEN its placeholder says "PIN" or differs from a placeholder read before the card went in (with no earlier placeholder, only "PIN" counts). The focused secure field's placeholder changing (Password → PIN) also counts, as the fallback. IF it doesn't switch, THEN it SHALL type nothing and log `typing:refused reason=field-unchanged`. Once it switches, IF focus is on the secure field and UNLOCK-24 passes, it SHALL press x, Delete, wait 100 ms and press Return, which submits an empty PIN; otherwise UNLOCK-25 applies. It SHALL never press Return or an arrow key first: while the card hides the field, either one presses loginwindow's password help button and opens the reset-password panel. Placeholders are compared, never logged. | K2: `TypingTargetCheck` (`fieldSwitched`, `treeFieldSwitched`, `switchDetected`, `firstMatch` bounds); lock-screen run 2026-12-02 (maintainer): x ⌫ ⏎ unlocked with no panel; ⏎ first and → first opened the reset-password panel |
| UNLOCK-28 | THE agent SHALL count an unlock as the watch's (the toast, the unlock count and the last-unlocked time) only IF, after it typed the PIN for that attempt, the token's sign with the login key went through the watch and succeeded. IF the person unlocks with Touch ID or the password during an attempt, THEN THE agent SHALL count nothing and the Mac app SHALL show no toast. (2026-12-02: Touch ID mid-attempt showed the toast and counted a watch unlock.) | K2: LockMachineCheck (Typed × watch signed, Typed × unlocked, Signed × unlocked, random walk); MacE2ECheck E2E-37; lock-screen run: maintainer |
| UNLOCK-23 | IF the agent can't read `agent-mode.txt`, or it says neither `watch` nor `local`, THEN THE agent SHALL sign, decrypt and agree nothing, and SHALL log `xpc:refused reason=mode-unreadable`. It SHALL never fall back to local keys. | K2: `StorageCheck` (`KeyStore.agentMode`); `AgentXPC` built |

## States and events

The agent's lock watcher, a pure `(state, event) -> (state, actions)` (AGENTS.md). Approving starts a timer whose expiry is "refused / timeout": 3 s when the link was already up, 5 s from the input when it was down (`unlock_cold_ms`). Typed starts a 7 s timer (UNLOCK-26). States: **Unlocked**; **Locked** (link down); **Linked** (locked, link up, idle); **Approving**; **Settling** (approved, waiting for the 0.9 s); **Typed** (waiting for the unlock); **Signed** (typed, and the token's sign went through the watch; UNLOCK-28); **Cooldown** (2 s after a failed attempt).

| State \ Event | lock | input | display wake | approved | refused / timeout | settle done | watch signed | unlocked | 30 s idle | cooldown done | switch off |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Unlocked | → Locked | ignored | ignored | ignored | ignored | ignored | ignored | ignored | ignored | ignored | stay |
| Locked | ignored | → Approving: connect, ask (if on; UNLOCK-22) | → Linked: connect (if on) | ignored | ignored | ignored | ignored | → Unlocked: remove card | ignored | ignored | stay, ask nothing |
| Linked | ignored | → Approving: ask (if on; UNLOCK-22) | ignored | ignored | ignored | ignored | ignored | → Unlocked: remove card, drop in 3 s | → Locked: drop | ignored | → Locked: drop |
| Approving | ignored | ignored (UNLOCK-2) | ignored | → Settling (same attempt; UNLOCK-21) | → Cooldown: remove card (same attempt) | ignored | ignored | → Unlocked: remove card, drop in 3 s | ignored | ignored | → Cooldown: remove card |
| Settling | ignored | ignored | ignored | ignored | ignored | → Typed: insert card, type, 7 s timer (if on; UNLOCK-26, -27); → Cooldown: remove card (if off) | ignored | → Unlocked: remove card, no type | ignored | ignored | → Cooldown: remove card, no type |
| Typed | ignored | ignored | ignored | ignored | ignored | ignored | → Signed (UNLOCK-28) | → Unlocked: remove card, no toast (Touch ID or password; UNLOCK-28), drop in 3 s | ignored | ignored | ignored |
| Typed, 7 s with no unlock | → Cooldown: remove card | | | | | | | | | | |
| Typed, PIN not typed (typing turned off at the last moment, a dry run, already unlocked, the field didn't switch (UNLOCK-27), or a reveal or submit check refused (UNLOCK-25)) | → Cooldown: remove card, no toast (UNLOCK-8) | | | | | | | | | | |
| Signed | ignored | ignored | ignored | ignored | ignored | ignored | ignored | → Unlocked: remove card, toast (UNLOCK-7), drop in 3 s | ignored | ignored | ignored |
| Signed, 7 s with no unlock | → Cooldown: remove card | | | | | | | | | | |
| Cooldown | ignored | ignored (UNLOCK-3) | ignored | ignored | ignored | ignored | ignored | → Unlocked: remove card | → Locked: drop | → Linked, or Locked if the link is down | stay |
| Any state, agent start | stay: remove card (UNLOCK-26) | | | | | | | | | | |

## Watch states and device count

| Watch state | Lock screen | After unlock |
|---|---|---|
| Ready, in range | unlocks (UNLOCK-1, -4) | toast (UNLOCK-7) |
| Off the wrist, locked, bedtime, theater, battery saver, paused | refused; nothing typed; the card stays out (UNLOCK-5) | – |
| Out of range | refused by the Mac's RSSI check (RANGE-2) | – |
| Unreachable | timeout at 3 s; nothing typed; the card stays out (UNLOCK-5) | – |
| Not paired | the agent asks nothing; the card is absent (PAIR-9) | – |

With 0 paired watches the agent watches nothing and the card is not registered. With 1, as above. Several watches per Mac are a non-goal for v0.

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01, -02, -03, -04, -05, -10 | n/a: this surface has no window, menu or control |
| CONV-MAC-06 | applies: the toast renders in both appearances (UNLOCK-9; DESIGN.md §1) |
| CONV-MAC-07 | applies: UNLOCK-10 |
| CONV-MAC-08 | applies: the toast only fades, so Reduce Motion changes nothing; Reduce Transparency uses DESIGN.md's solid fill |
| CONV-MAC-09 | applies via setup: Accessibility is asked for in its own step (MAC-5) |
| CONV-WEAR-01…04, -06, -08 | n/a: no watch screen here (watch-app.md) |
| CONV-WEAR-05 | applies: UNLOCK-15; the unlock haptic means "a Mac asked and I said yes" and nothing else |
| CONV-WEAR-07 | applies: UNLOCK-13, UNLOCK-14 (Mac side); WATCH-7 (watch side) |
| CONV-WU-01 | applies: "Watch states and device count" |
| CONV-WU-02 | applies: "Watch states and device count" |
| CONV-WU-03 | applies: UNLOCK-5; nothing is drawn on the lock screen |
| CONV-WU-04 | applies: UNLOCK-6, UNLOCK-18…21; WATCH-3 |
| CONV-WU-05 | applies: UNLOCK-17 |
| CONV-WU-06 | applies: the toast copy in UX.md §7 |
| CONV-WU-07 | applies: the table above |
| CONV-WU-08 | applies: the toast states the result ("unlocked this Mac") |
| CONV-WU-09 | applies: the Unlock with Watch switch (MAC-2) is the way out |
| CONV-WU-10 | applies: UNLOCK-12; NFR.md |

## Non-goals

- Anything outside the lock screen: admin prompts, sudo, Keychain prompts, App Store, Apple Pay.
- The first login after a restart (FileVault).
- Drawing on the lock screen (beyond-v0.md: the pill).
- Explaining a refusal on the Mac. The watch's status line does that (WATCH-1).
- Several watches per Mac.
- Using Apple Watch Auto Unlock or any other private Apple integration. The unlock goes through a public smart card only (decided 2026-11-16).

## Open questions

- UNLOCK-5: the account password doesn't work while the card is present (2026-12-01), so the card is absent by default and the agent adds it only for an approved attempt (option (b), decided 2026-12-02 after the transient-card runs; UNLOCK-26).
- UNLOCK-1: moving the mouse is a trigger, like a key press (decided 2026-11-17).
