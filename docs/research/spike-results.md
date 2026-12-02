# Wear OS unlock — feasibility spike results (2026-11-16)

> **Lab notebook (2026-11-16).** The raw results of the feasibility passes, kept as written. The contract is [../ARCHITECTURE.md](../ARCHITECTURE.md) and [../PROTOCOL.md](../PROTOCOL.md). File paths below are relative to the repository root.

Status of risks R1–R8 after the implementation spike. Numbers below were
measured on the test machine (macOS 26.3 arm64) and the Galaxy Watch6 Classic
(SM-R955F, Android 16 / API 36) unless marked **user test**.

## Summary

| # | Risk | Status | Key numbers / notes |
|---|---|---|---|
| R1 | Lock-screen timeout with slow sign/ECDH | **implemented + delay verified; lock-screen test pending** | `--register --delay-ms N` sleeps N ms before each local sign/ECDH; measured 1002–1007 ms/op at N=1000, signature+ECDH still verify |
| R2 | Sandboxed token extension → user Agent | **PASS** | Agent computed sign + ECDH itself (own log lines); Mach service `group.io.github.marcoslor.watchunlock.agent`; app-group only, no temporary exception |
| R3 | Mac BLE + TCC + wake reconnect | **PASS (core), user sleep tests pending** | round trip p50 180 ms / p95 212 ms (n=50); reconnect+sign 1.2–2.5 s; TCC needs one Allow click |
| R4 | GATT server survives screen-off Doze | **soak running** | 65 min, 1 sign / 60 s, watch screen off |
| R5 | Keystore gating on Wear OS | **PASS (on-wrist)**; off-wrist **user test** | sign+ECDH work with screen on **and** off while on wrist, for both `setUnlockedDeviceRequired` variants |
| R6 | ECDH output format / KDF | **PASS** | X9.63 KDF byte-identical to `SecKeyCopyKeyExchangeResult` (60/60 checks); watch raw secret matches Mac's (PASS) |
| R7 | End-to-end latency | **not measured** | needs lock-screen run (parent/user); components: BLE ~180–240 ms + XPC ~1–5 ms |
| R8 | bedtime/theater readable without Shizuku | **PASS** | `Settings.Global` reads return values (0/0 = off), no exception |
| — | Wire-up (keys on watch) | **PASS** | TokenProbe sign+ECDH via watch, both verified; no private key on the Mac |

## R2 — sandboxed extension reaches the Agent (verified)

- **Mach service name:** `group.io.github.marcoslor.watchunlock.agent`
  (app-group-prefixed; in `TokenConstants.agentMachServiceName`).
- **Agent entitlements** (`Agent/Agent.entitlements`): only
  `com.apple.security.application-groups = [io.github.marcoslor.watchunlock]`.
- **Extension entitlements:** `com.apple.security.app-sandbox = true` +
  the same app group. **No** `temporary-exception.mach-lookup.global-name`.
- Agent log evidence (pid 87813), from
  `log show --predicate 'subsystem == "io.github.marcoslor.watchunlock.agent"'`:
  - `sign key=key-1 alg=algid:sign:ECDSA:message-X962:SHA256 bytes=32`
  - `sign key=key-1 -> 71 bytes` (71/72-byte DER ECDSA signatures)
  - `keyExchange key=key-2 alg=algid:keyexchange:ECDH:KDFX963:SHA256 peerBytes=65 size=32 sharedInfo=-1`
  - `keyExchange key=key-2 -> 32 bytes`
- TokenProbe through the token: sign p50 1 ms, ECDH p50 1 ms (keys were local
  software keys for this test). Card deactivated afterwards.

## R3 — Mac BLE central (measured)

`BleProbe` (standalone CLI) and the Agent share `WatchBleCentral`. The watch GATT
service is `8d53dc1d-1db7-4cd3-868b-8a527460aa84` (characteristics `…aa85`–`…aa8a`).

- **Cold discovery:** 0.45–2.5 s (varies with BLE advertising/rotating address).
- **Connect + service/characteristic discovery:** 0.68–0.85 s.
- **First sign:** 90–148 ms once connected.
- **Steady state, n=50:** sign p50 **180 ms**, p95 **212 ms**, max 538 ms;
  ECDH p50 **195 ms**, p95 **240 ms**, max 300 ms. (An earlier n=20 run:
  sign p50 91 ms / p95 120 ms, ECDH p50 105 / p95 121.)
- **Reconnect + first sign:** 1.22–2.50 s (criterion ≤ 1.5 s; borderline).
- **Verification:** signature verifies against the watch key (`PASS`);
  watch raw ECDH secret equals the Mac's local computation (`PASS`, 32 vs 32 B).
- **TCC:** The LaunchAgent needs Bluetooth permission. On first use macOS shows
  **"WatchUnlockAgent would like to use Bluetooth"** → click **Allow**
  (System Settings → Privacy & Security → Bluetooth → enable WatchUnlockAgent).
  With ad-hoc signing the grant is **not persisted** (`DB Action:None`) and each
  rebuilt/re-launched agent re-prompts (~20 s, during which `CBCentralManager`
  stays `.unknown`). **Fixed** by signing the Agent with the stable local
  identity **"WatchUnlock Local Signing"**: after one Allow click, a full
  rebuild + reinstall no longer prompts (`AgentProbe --ble: OK scan+connect+sign`).
  Use a Developer ID / stable signature for the product.
- **Display-sleep / system-sleep tests:** scripted for the user
  (`smartcard-poc/measure-ble.sh`); not run here.

## R4 — GATT server with the screen off (soak)

- Runner: `BleProbe --soak-minutes 65 --interval 60` (one sign per minute),
  watch screen off (`KEYCODE_SLEEP` → `mWakefulness=Dozing`), foreground service
  `connectedDevice` running.
- **Result (finished):** `SOAK DONE total=49 ok=12 fail=37 success=24.5% reconnects=37 p50=187ms p95=652ms`
  → **R4 FAIL as measured, cause unproven.** The soak didn't log why requests failed. Every failure was followed by a *successful* reconnect, so the GATT server and advertising stayed alive.
  At 02:31 the watch was answering every sign with `gate:bedtime`: Bedtime mode had come on overnight, and the app's own gate rejects every request while it's on. That's the most likely explanation for most failures (the gate working as designed), not Doze.
  **Re-run needed** in daytime with the fixed soak, which now logs `why=` per failure.

## R5 — Android Keystore gating (on-wrist verified)

Keys generated in the watch app (`Keys.kt`), all P-256:

| alias | purpose | gating |
|---|---|---|
| `watch-key-1` | SIGN, digests SHA-256/384/512 | none |
| `watch-key-1-unlocked` | SIGN, SHA-256/384/512 | `setUnlockedDeviceRequired(true)` |
| `watch-key-1-none` | SIGN, `DIGEST_NONE` (raw digest) | none |
| `watch-key-1-none-unlocked` | SIGN, `DIGEST_NONE` | `setUnlockedDeviceRequired(true)` |
| `watch-key-2` / `watch-key-2-unlocked` | AGREE_KEY (ECDH) | none / unlocked-required |

Self-test results (`WatchUnlockSelfTest` log tag):

- **Screen ON, on wrist:** gates `onBody=true keyguard=false bedtime=false theater=false batterySaver=false`; `signMessage` PASS (20–43 ms) for both sign variants; `signDigest` (DIGEST_NONE key) PASS (38 ms); ECDH PASS (27–61 ms) for both variants.
- **Screen OFF (Dozing), on wrist:** `onBody=true keyguard=false`; `signMessage` PASS (~20 ms), ECDH PASS (~22–26 ms), both variants. → the watch stays "unlocked" while on the wrist.
- **Finding:** a raw-digest signature (`NONEwithECDSA`) fails on a key generated
  with SHA digests (`InvalidKeyException: Keystore operation failed`); a separate
  `DIGEST_NONE` key is required. Implemented.
- **Off-wrist:** user step (`watch-app/off-wrist-test.sh`). Expected: `onBody=false`,
  `keyguardLocked=true`, the `-unlocked` keys fail; the app's own off-body gate
  also rejects protocol requests.

## R6 — ECDH format / X9.63 KDF (verified)

- `performKeyExchange` at unlock asks for `algid:keyexchange:ECDH:KDFX963:SHA256`
  with `requestedSize=32`, `sharedInfo=nil` (as observed via TokenProbe; the
  real unlock may request the SHA-512 variant seen during pairing — all are
  supported).
- `SecKeyCopyKeyExchangeResult(..., .ecdhKeyExchangeStandardX963SHAxxx, ...)`
  returns `KDF(Z)` where `Z` is the raw 32-byte ECDH secret and
  `KDF = SHA(Z || counter_be32 || SharedInfo)` concatenated and truncated.
- `Sources/Shared/X963KDF.swift` reproduces this **byte-for-byte**: 60/60 checks
  passed (SHA-256/384/512, standard and cofactor, sizes 16/32/48/64/100,
  sharedInfo nil/empty/present).
- Against the watch: `verify ecdh(key-2): PASS (32 vs 32 bytes)` — the watch's
  raw secret with the Agent's KDF matches the Mac's local computation for the
  same peer.

## R8 — bedtime / theater mode

- `Settings.Global.getInt(resolver, "setting_bedtime_mode_running_state", 0)`
  and `"theater_mode_on"` are readable from the app with **no Shizuku** and no
  exception; both returned `0` (off) on the test watch.
- Not verified with the modes actually enabled (that would require changing
  system settings, which the spike forbids). Values are read on every request
  and gate the operation.

## Wire-up — private keys on the watch (verified)

- `Agent` has `WatchRemoteSigner`: converts the requested algorithm to a SHA-256
  digest, signs on the watch (`watch-key-1-none`), and for ECDH sends the peer
  point and applies `X963KDF` locally.
- `SmartCardPoc --keys-from-watch`: reads the watch's public keys over BLE,
  builds both certificates with the TBS signed **through the watch's key-1**,
  and registers the token with `configurationData = { useWatch: true }`
  (**no private keys on the Mac**). `agent-mode.txt` selects watch mode.
- TokenProbe result:
  - `sign(key-1) -> 71/72 bytes` (steady 76–390 ms), `verify sign(key-1): PASS`
  - `ecdh(key-2) -> 32 bytes` (steady 120–210 ms, occasional ~1 s outliers),
    `verify ecdh(key-2): PASS (32 vs 32 bytes)`
  - Watch log: `SIGN alias=watch-key-1-none digest=32B -> 72B`,
    `ECDH alias=watch-key-2 peer=65B -> 32B`.
- Caveat observed once: after the extension was reloaded, ctkd dropped the token
  config and the keys vanished from the keychain; `--keys-from-watch` re-created
  it. Worth investigating for the product.

## Exact commands for the user

### R1 — lock-screen delay test (user/parent only)

```sh
cd smartcard-poc
./build.sh
./build/Debug/SmartCardPoc.app/Contents/MacOS/SmartCardPoc --register --delay-ms 1000   # then 250/3000/8000
# pair (if not already): sc_auth pair -u "$USER" -h <HASH from output>
# lock the screen, press a key (pinhelper types the throwaway PIN), record which delay still unlocks
./build/Debug/SmartCardPoc.app/Contents/MacOS/SmartCardPoc --deactivate
```

### R3 — display-sleep / system-sleep tests (user)

```sh
cd smartcard-poc
(cd BleProbe && ./build.sh)
./measure-ble.sh            # prompts before sleeping the display / the Mac
```

### R5 — off-wrist test (user, physically remove the watch)

```sh
cd watch-app
./off-wrist-test.sh
# follow the prompts: baseline on wrist, then take the watch off for ~15 s
```

## Files created / changed

Created:
- `watch-app/` — Gradle Wear OS app (`app/src/main/kotlin/io/github/marcoslor/watchunlock/`:
  `Keys.kt`, `Gates.kt`, `Framing.kt`, `WatchUnlockService.kt`, `SelfTest.kt`,
  `MainActivity.kt`), `off-wrist-test.sh`.
- `smartcard-poc/Sources/Shared/X963KDF.swift`
- `smartcard-poc/Sources/Shared/WatchProtocol.swift`
- `smartcard-poc/Sources/Shared/WatchBleCentral.swift`
- `smartcard-poc/Sources/Shared/WatchRemoteSigner.swift`
- `smartcard-poc/Sources/Shared/BleMeasure.swift`
- `smartcard-poc/Sources/Shared/BleSoak.swift`
- `smartcard-poc/R6/main.swift` (KDF test)
- `smartcard-poc/BleProbe/` (main.swift, build.sh)
- `smartcard-poc/AgentProbe/` (main.swift, build.sh)
- `smartcard-poc/measure-ble.sh`

Changed:
- `Agent/AgentSources/AgentXPC.swift` (watch mode + per-op logging + `bleProbe`)
- `Agent/AgentSources/main.swift` (`--ble-measure`)
- `Agent/build-agent.sh` (new sources, stable signing identity)
- `Sources/Shared/TokenConstants.swift`, `XPCProtocol.swift`
- `Sources/Extension/Token.swift` (`useWatch`)
- `Sources/App/TokenRegistrar.swift` (`useWatch`, no keys in config)
- `Sources/App/ContentView.swift` (`generateAndRegisterFromWatch`)
- `Sources/App/SmartCardPocApp.swift` (`--keys-from-watch`)
- `Sources/App/CertBuilder.swift` (issuer override, `assemble`)
- `App/Info.plist` (`NSBluetoothAlwaysUsageDescription`)
- `SmartCardPoc.xcodeproj/project.pbxproj` (add WatchProtocol/WatchBleCentral to app target)
- `Probe/TokenProbe.swift` (signature + ECDH verification)

## Current machine state

- Card: **deactivated** (`SmartCardPoc --deactivate`); pairing record remains if one exists.
- Agent: **installed and running** (`io.github.marcoslor.watchunlock.agent`, LaunchAgent, gui/501).
- Watch app: **installed**, package `io.github.marcoslor.watchunlock`, foreground service running.
- `agent-mode.txt` = `watch` in the app-group container.


## Pass 2 (2026-11-16 night): watch-gated typing, transport auth, gated keys, hygiene

The watch was **not reachable over adb** for this whole pass. It doesn't show up in `adb mdns services`; only the phone does. Bedtime mode was also on. So the **v2 watch app is built and unit-tested but NOT installed**: the watch still runs the v1 app. Anything that needs v2 on the watch is marked *built only*.

| Item | Status | Evidence |
|---|---|---|
| 1. Watch-gated typing (`APPROVE`, Agent `LockWatcher`, `--no-typing`, `agent-typing.txt`) | **built**; Agent installed and running, typing **off** | Agent logs `typing=off`; `accessibilityTrusted=false` (grant needed before the real test) |
| 2. Transport auth + pairing | **built + cross-platform unit-tested**; on-device **not run** | `ProtocolTest` 7/7 pass on the JVM against Swift-generated vectors: frame bytes + HMAC identical; replay, stale, future, zero-MAC, wrong key, tampered, v1 and unpaired all rejected; pairing commit/code/HKDF/ECDH identical |
| 3. Unlocked-device-required keys | **built** (protocol uses `watch-key-1-none-unlocked` / `watch-key-2-unlocked`, which already exist, so no regeneration) | new hash **not available**: needs v2 on the watch + pairing |
| 4. Persistent link while locked | **built** (connect on lock / display wake / system wake / key press / 20 s keepalive; drop 60 s after unlock) | **not measured** (needs v2 watch). Connection interval: no public API on either side (see README §13) |
| 5a. Leftover private keys | **done** | `private-key.der`, `wrap-private-key.der` deleted (backup in the session scratchpad); `--register` in watch mode now refuses |
| 5b. ctkd config drop | **investigated + repair verified** | Could not reproduce the drop: config survived an app rebuild, an extension cdhash change and `pluginkit -e ignore/use`. Repair verified: with config removed and desired=active, an Agent restart re-registered it (`repair(agent start): token config MISSING … re-registering` → `REGISTERED`). After `--deactivate` (desired=inactive), a restart did **not** re-register. |
| 6. R4 soak | **finished, 24.5 %** | see R4 above |
| 7. `real-unlock-test.sh` / `stop-test.sh` | **written**, syntax-checked, not run | |

### To finish on-device (needs the watch on adb, the user awake, bedtime off)
```sh
cd watch-app && JAVA_HOME=/opt/homebrew/opt/openjdk@17 ./gradlew assembleDebug
adb -s "$WATCH_SERIAL" install -r app/build/outputs/apk/debug/app-debug.apk
adb -s … shell pm grant io.github.marcoslor.watchunlock android.permission.POST_NOTIFICATIONS
adb -s … shell am start-foreground-service -a io.github.marcoslor.watchunlock.START io.github.marcoslor.watchunlock/.WatchUnlockService
cd ../smartcard-poc
BleProbe/build/BleProbe --rounds 3                      # unauthenticated: expect "auth:…" rejections
Agent/build/WatchUnlockAgent.app/Contents/MacOS/WatchUnlockAgent --pair        # confirm the code on the watch
Agent/build/WatchUnlockAgent.app/Contents/MacOS/WatchUnlockAgent --auth-test   # expect 1 & 10 OK, rest auth:*
Agent/build/WatchUnlockAgent.app/Contents/MacOS/WatchUnlockAgent --latency 50
Agent/build/WatchUnlockAgent.app/Contents/MacOS/WatchUnlockAgent --approve-test  # watch buzzes
./real-unlock-test.sh     # prints the new HASH + sc_auth commands
```

## Pass 3 (2026-11-16 13:15–13:22): REAL lock-screen unlock with keys only on the watch — PASS

- v2 watch app installed. Unauthenticated BleProbe → `auth:required` / `auth:not-paired` (as intended).
- Pairing: 6-digit code confirmed on the watch → `PAIRED`.
- `--auth-test`: 1 & 10 OK; replay/zero-MAC/wrong-key/stale/future/tampered/unauth/v1 all rejected.
- `--latency 50`: ping p50 164 ms; sign p50 180 / p95 299 ms; ECDH p50 182 / p95 270 ms; reconnect p50 1.6 s; approve 390 ms.
- sc_auth: unpaired <hash>, paired **<key-1 pubkey hash>** (pubkey SHA-1 of watch key-1; <hash> is the wrap key). Note: `--keys-from-watch` prints the *certificate* SHA-1 (<hash>), which is NOT the sc_auth hash.
- Lock-screen runs (user, ~10 tries): on wrist → unlocks every time, no password/keychain prompt; off wrist / watch locked → watch refuses (`gate:off-body,keyguard-locked`), nothing typed.
  - key press → watch approve 110–460 ms → PIN typed at ~1.0 s (fixed 0.9 s lock-screen settle wait) → watch SIGN (25–55 ms) + ECDH (60 ms) → "screen unlocked" at **1.7–3.0 s** after the key press. R1 and R7 pass.
  - Defense in depth seen live: 13:21:17 approved, watch removed right after → SIGN refused `gate:off-body` → Mac stayed locked.
- Fixed: `real-unlock-test.sh` aborted at the Accessibility check under `set -e` when the log had no match.
- Triggers confirmed by the user: lid open, any key, and trackpad touch all start the watch-approved unlock (same set of triggers as Apple's 'wake your Mac').

## Pass 4 (2026-11-16 13:30–14:11): proximity (RSSI) + battery

**RSSI walk** (`smartcard-poc/rssi-walk.sh`, results in `smartcard-poc/rssi-runs/walk1`, Mac-side `readRSSI`, ~1 sample/s, TX HIGH adv):
typing -53 · lap -57 · arm away -61 · 1 m facing -54 · 1 m back turned -67 · 2 m -59 · 3–4 m -64 · next room -79…-84 then disconnect (medians).
→ RSSI cannot enforce 1 m (body shadowing > distance). It can tell "in the room, roughly facing" from "far / behind a wall". There's no better ranging available: the watch has no wifi.rtt / wifi.aware / uwb, and the Mac has no public Wi-Fi ranging, Wi-Fi Direct, UWB or Channel Sounding.

**Proximity rule (built):** the Mac reads RSSI at approve time; a borderline read (±5 dB) gets a second read and the average decides. Threshold is per pair = keyboard median − 17, clamped to [-75, -62], set by `WatchUnlockAgent --rssi-calibrate` (also runs after `--pair`) and stored in `rssi-threshold.txt` (app group). The watch keeps its own -80 floor.
Calibrated here: keyboard -47 → threshold **-64**. Approval walk (`approve-walk.sh`, 3 tries each): keyboard 3/3, lap 3/3, 1 m back turned 1/3, 3–4 m 0/3, next room 0/3, back 3/3.

**Approval window (built, watch):** SIGN/ECDH are refused (`gate:not-approved`) unless an APPROVE (which carries the RSSI check) happened in the last 15 s, and the window is cleared on disconnect. This closes the bypass where someone types the throwaway PIN by hand. Verified: 5/5 sign + 5/5 ECDH refused without approval. Note: `sc_auth pair` / `--keys-from-watch` now need a `WatchUnlockAgent --approve-test` right before them.

**Battery (built):**
- Mac: no connect on lock, no 20 s keepalive, no connect on (dark) system wake. Connects only on display wake / user activity while locked. Drops after 30 s of lock-screen idle and 3 s after unlock ("drop right away", user's choice).
- Watch: advertising stops while a Mac is connected, and is **paused whenever an unlock could not succeed** (off wrist, watch locked, bedtime, theater, battery saver). Event-driven via the off-body sensor, Settings.Global observers, and power-save / user-present / screen broadcasts. TX power MEDIUM.
- Measured: `ADVERTISE_MODE_BALANCED` made Mac reconnects 8.7 s p50 (vs 1.5 s for LOW_LATENCY), so LOW_LATENCY stays. Reconnect p50 1.1 s.
- Real lock-screen run after 2.5 min locked (link down): key press → approve 2.7 s (includes reconnect) → unlocked 4.6 s. The user: "felt fine". Before (always connected): 1.7–3.0 s.
- NOT yet measured: actual mAh/h. Needs a multi-hour window with wireless debugging OFF (adb over Wi-Fi keeps the watch's Wi-Fi awake and dominates drain), comparing service running vs stopped.

## Pass 5 (2026-11-16 14:20–14:27): drawing over the lock screen — PASS (private API)

`smartcard-poc/LockOverlay/` uses private SkyLight calls: `SLSSpaceCreate`, `SLSSpaceSetAbsoluteLevel`, `SLSShowSpaces` and `SLSSpaceAddWindowsAndRemoveFromSpaces(…, 7)` on a borderless, transparent, click-through NSWindow.
- Absolute level 100: hidden by the lock screen. Level **≥ 400**: visible over the lock screen on macOS 26.3 (the user saw it; screenshot `LockOverlay/lockscreen-level-1000.jpg`).
- Animation: the Core Animation spinner runs, and app-driven redraw (display link) holds **60 fps** while locked (the panel's refresh rate).
- `screencapture` from the user session captures the lock screen *with* the overlay, which is useful for automated checks.
- The first run had no display-sleep assertion, so the display slept; the overlay process now holds `PreventUserIdleDisplaySleep` while shown.
