# Roadmap

Status: `[ ]` todo · `[~]` in progress · `[x]` done (verified on the real Mac and watch).

## Done: feasibility (2026-11-15/16)

- [x] A persistent CryptoTokenKit token unlocks the lock screen, with a separate wrap key for the login keychain (R6).
- [x] Its private keys live only on the watch, in Android Keystore. Sign and ECDH go over authenticated BLE (protocol v2).
- [x] Watch-gated typing: on the wrist, unlocked, not bedtime, theater or battery saver. Real lock-screen unlock in 1.7–3.0 s (Pass 3).
- [x] Triggers: key, trackpad, lid.
- [x] RSSI range rule with a per-pair threshold; a 15 s approval window that stops hand-typed PINs (Pass 4).
- [x] Battery: drop the link right away; the watch advertises only when an unlock could succeed (Pass 4).
- [x] Drawing over the lock screen works through private SkyLight at level 400 and up, at 60 fps (Pass 5). Not used in v0.

## P1: before v0 can ship

- [ ] **Password fallback** (UNLOCK-5). Spike answered 2026-12-01: the password does **not** work in the "PIN" field while the card is present, so after a restart (no Touch ID) a broken agent locks the person out. Pick the remedy in unlock.md's open question (recommended: the card is registered only for an approved attempt), then the maintainer checks at the lock screen that the password field comes back.
- [~] **Protocol v4** (PROTOCOL.md): end-to-end AES-256-GCM with one key per direction, persisted rolling counters against replay, reply-to-request binding with a type check, strict frame sizes, and the watch name at pairing. v4 is coded on both sides with rejection tests, and fixes the reflection and length flaws found in review (THREAT-MODEL, "Fixed in review"). The maintainer still re-pairs and runs the on-device check. `gate:paused` and the one-time PIN remain planned.
- [ ] **One-time PIN spike:** does the token receive the typed PIN through `TKTokenPasswordAuthOperation` at the lock screen, with the login keychain still unlocking? If yes, the PIN becomes a one-time code per approval.
- [~] **The agent's XPC accepts only our token**, checked by code signature both ways, with no probe methods (UNLOCK-18…20). Built, and `build.sh` signs the token with the agent's certificate; the maintainer checks the token still loads and the peers accept each other.
- [ ] **A watch with no screen lock** (WATCH-4): check whether the keys still work, then add the rule.
- [ ] **Soak and battery** (NFR: `soak_success_pct`, `watch_drain_mah_per_h`): an 8 h run with the screen off, on the wrist, with wireless debugging off.
- [ ] **Signing:** check that Accessibility and Bluetooth access survive an update on a second Mac with one self-signed certificate (MAC-10).

## v0: the build order

1. [~] **Protocol v4:** one key per direction, strict sizes, counters below 2^63 and the reply type check are coded on both sides, with rejection tests (K1 22, Swift 20). `gate:paused` and `gate:no-screen-lock` are coded and unit-tested. Still pending: the on-device re-pair and check.
2. [~] **Agent:**
   - [~] the lock watcher as a pure state machine, with the transition table in specs/unlock.md tested (K2), attempt ids (UNLOCK-21) and nothing while off (UNLOCK-22): built, pending a lock-screen run;
   - [~] the 2 s cooldown (UNLOCK-3): built, pending a lock-screen run;
   - [~] the XPC caller check (UNLOCK-18…20): built and K2-tested, pending the on-device check;
   - [~] the "unlocked by the watch" event (`AgentStateStore`, distributed notifications), RSSI logging (`UNLOCK-17`), and Accessibility state monitoring (`MAC-5`, `MAC-7`): built, pending on-device check.
3. [~] **Mac app (`macos/`):** `WatchUnlock.app`, whose executable also runs as the agent (`--agent`, MAC-21; a user LaunchAgent without a Team ID, MAC-13), bundling `WatchUnlockToken.appex`. Holds the menu bar item, one Settings pane with a Troubleshooting section, guided setup (Welcome, QR, Pair, Login link with `PAIR-11` public-key hash, Accessibility, Try it), the `NSGlassEffectView` toast (`UnlockToastPanel`), and Uninstall (specs/mac-app.md). Built and K2-tested (`MacAppStateCheck`, 26 checks); pending on-device run.
4. [~] **Watch app (`watch-app/`):** Wear Compose Material 3 UI with Home status line, Pause (`gate:paused`), pairing with `Replace {old Mac}?` and 120 s timeout, first-open onboarding, `IMPORTANCE_MIN` "WatchUnlock is on" notification, `DESIGN.md §2` unlock haptic candidates without unlock notifications, `ApprovalWindowMachine` + `PairingMachine` + `WatchStatus` + `UnlockHaptic` (K1 unit-tested), and `BootReceiver` (specs/watch-app.md). Built; pending on-device install & haptic feel pick (WATCH-5).
5. [~] **Range:** silent 1 Hz RSSI sampling during setup (`RANGE-1`) and Close · Room · Wide (`RangeSetting`, `RssiPolicy`, `MacAppStateCheck` K2-tested). Pending on-device calibration run.
6. [~] **Packaging:**
   - stable signing (`WatchUnlock Local Signing` across app, token extension, and embedded agent, version from `VERSION`);
   - [INSTALL.md](INSTALL.md) "Open Anyway" guide for Gatekeeper and `scripts/package-release.sh`;
   - Sparkle (still a proposal requiring maintainer sign-off) or manual GitHub Releases download.
7. [~] **Tests:** K2 Mac checks (`scripts/test-mac.sh`: protocol, lock machine, XPC policy, Mac app state & range) beside the watch's K1 (`WatchStatusTest`, `ApprovalWindowMachineTest`, `PairingMachineTest`, `UnlockHapticTest`), plus `.github/workflows/mac.yml` alongside `ci.yml` and `watch.yml`.

## Before the repository goes public

- [x] The name: WatchUnlock (kept 2026-12-02). Bundle ids, the app group, the XPC name, log subsystems and the watch app's package are `io.github.marcoslor.watchunlock…`.
- [ ] The icon.
- [ ] Remove `smartcard-poc/Helper/pinhelper.swift` (unsafe: it types without the watch), or keep it behind a loud README warning.
- [ ] A README picture of the toast.

## Later

[design/beyond-v0.md](design/beyond-v0.md):
- **Check range** on the watch, the live range line in Settings, and Measure Again (range.md, RANGE-5…7 and -9);
- the lock-screen pill with refusal reasons;
- [Lock it] on the watch;
- away alerts;
- the activity log;
- self-tuning range;
- a tile and a complication;
- Pause with a timer;
- several Macs per watch.
