# Architecture

How the Mac and the watch unlock the lock screen. This is the contract, together with [PROTOCOL.md](PROTOCOL.md). The history and the measurements behind it are in [research/feasibility.md](research/feasibility.md) and [research/spike-results.md](research/spike-results.md).

## The idea

macOS can unlock the lock screen with a smart card, so WatchUnlock is one:

- a CryptoTokenKit token whose private keys are on the watch;
- an agent that asks the watch to approve each unlock, then adds the card and types an empty PIN on the person's behalf.

The PIN means nothing. What unlocks the Mac is the watch signing, and agreeing a key, through the token.

The card is transient (UNLOCK-26). While it is registered, the lock screen, every admin prompt and `sudo` ask for its PIN and refuse the account password, so the agent adds it only for an approved attempt and removes it as soon as the attempt ends. The `sc_auth` pairing stays; only the token's configuration comes and goes.

```
 lock screen ──(key, trackpad, lid)──► Agent ══ BLE, protocol v4 ══► Watch app
      │                                 │  APPROVE (RSSI checked        │  Keystore keys
      │◄─ card on, x ⌫ Return, card off ┘   on the Mac first)           │  gates: on wrist, unlocked,
      ▼                                                                  │  not bedtime / theater /
 authorizationhost ─► ctkd ─► Token extension ──XPC──► Agent ══ SIGN / ECDH ═╝  battery saver; 15 s window
```

1. While the Mac is locked, the agent watches the HID idle timer. A key press, a trackpad touch, a mouse move or the lid opening resets it.
2. The agent connects to the watch if needed and reads the RSSI. If the reading is in range, it sends `APPROVE`. The watch checks its gates and opens a 15 s window.
3. About 0.9 s after the input, when the lock screen takes input, the agent adds the card (`WatchUnlock --card-on`). Within 3 s loginwindow swaps the password field for the card's PIN field; the agent finds that field by walking loginwindow's windows, since focus may sit on a button. The agent then types `x`, Delete and Return through CGEvent: `x` reveals the hidden field, and the empty PIN is submitted (UNLOCK-27). When focus is not on the field, it types `x` alone and goes on only once that `x` sits alone in loginwindow's secure field; Return only ever lands on that field (UNLOCK-25). This needs Accessibility.
4. macOS sees a card login. It asks the token to sign with key-1 and to agree a key with key-2. key-2 unlocks the login keychain. The token forwards both requests over XPC to the agent, which sends them to the watch.
5. The watch serves both only inside its window, and macOS unlocks. That takes 1.7–3.0 s from the input with the link up, and about 4.6 s from a dropped link.
6. The agent removes the card (`WatchUnlock --card-off`) on the unlock, or when the attempt ends without one: a refusal, a skipped type, or 7 s after typing. It also removes it when it starts, in case it died with the card in. It counts the unlock as the watch's only if the sign in step 4 went through the watch (UNLOCK-28).

## The Mac side (`smartcard-poc/` today)

| Piece | What it is | Where |
|---|---|---|
| Token extension | A CryptoTokenKit token, sandboxed, registered only during an approved attempt (UNLOCK-26), with class `io.github.marcoslor.watchunlock.token`. It holds two identities, key-1 (login, ECDSA P-256) and key-2 (wrap, ECDH P-256). It holds no private keys: every operation goes to the agent. | `Sources/Extension/` |
| Agent | A LaunchAgent in the user's session that keeps running while the Mac is locked. It owns CoreBluetooth, the watch link, the lock watcher and the typing. It serves the token over XPC (`group.io.github.marcoslor.watchunlock.agent`), and accepts only the token: the token's identifier and the same leaf certificate as its own signature, or, in an ad hoc build, the token's exact cdhash pinned in the agent's Info.plist (UNLOCK-18). The token checks the agent the same way, or, ad hoc, validates the agent inside its own app and requires that agent's cdhash (UNLOCK-19). | `Agent/AgentSources/` |
| Setup app | Today a debug app: it registers and deactivates the token and builds the certificates, which are signed by the watch through key-1. In v0 it becomes `WatchUnlock.app` (specs/mac-app.md). | `Sources/App/` |
| Shared | The BLE central and protocol v4 (AES-256-GCM framing with one key per direction, strict parsing, rolling counters, reply binding and type check), channel-key storage, the watch name, the X9.63 KDF, and the RSSI policy. | `Sources/Shared/` |

Stored on the Mac:

| What | Where |
|---|---|
| K_m2w ‖ K_w2m (two 32-byte AES-256-GCM keys, 64 bytes) | Login Keychain, generic password, service `io.github.marcoslor.watchunlock.session-key` (replaces the v3 single key; any other stored length means "not paired"). The agent caches them in memory. K_mac is never stored. |
| Rolling counters | `rolling-counters.bin` (two big-endian UInt64s, mode 0600) in the same folder. Send counter saved before a frame leaves, received counter saved before acting. |
| Watch name | `watch-name.txt` in the same folder, from the PAIR_HELLO reply with a trailing `" (XXXX)"` Bluetooth suffix stripped. |
| Public keys and certificates of key-1 and key-2 | `~/Library/Application Support/WatchUnlock/`, shared by the app and the agent. Not the app-group container: with SIP on, macOS denies a build with no provisioning profile or Team ID every read in it (MAC-11). The token extension reads nothing from disk. |
| RSSI threshold | `rssi-threshold.txt` in the same folder. |
| Typing mode (on, dry run, off) | `agent-typing.txt` in the same folder. `stop-test.sh` writes off. |
| The login link | One `sc_auth` pairing: key-1's public key hash against the user. |

## The watch side (`watch-app/`)

| Piece | What it is |
|---|---|
| `WatchUnlockService` | A foreground service (`connectedDevice`) running a GATT server. It advertises only while an unlock could succeed. Advertising uses LOW_LATENCY mode at MEDIUM TX power: BALANCED made reconnects 8.7 s at p50. |
| `Keys` | The Android Keystore P-256 keys, with `setUnlockedDeviceRequired(true)`. key-1 signs raw digests (NONEwithECDSA), and key-2 agrees keys. They are made on the watch and can't be exported. |
| `SessionKey` | The pairing's two AES-256-GCM keys: `watch-key-m2w` (decrypt only) and `watch-key-w2m` (encrypt only), imported into Keystore. The Keystore picks the IV on encrypt; K_mac is held only until PAIR_FINISH. |
| `Gates` | The off-body sensor (type 34), the keyguard, bedtime and theater from `Settings.Global`, and battery saver. It is event-driven: a sensor listener, content observers and broadcasts. |
| `RequestAuth` | Strict v4 framing (never throws), K_m2w decryption with the request counter in the AAD, counter above the last accepted with its top bit clear (persisted in app-private `SharedPreferences`), timestamp within ±5 s. A failed counter save refuses the request. |
| `Pairing` | The commitment-based pairing (PROTOCOL.md), including the watch name in the HELLO reply. |

## Lifecycles

Every mode, retry, handshake and lifecycle is a pure `(state, event) -> (state, actions)` state machine (AGENTS.md):

| Lifecycle | Machine | Spec / Contract |
|---|---|---|
| Lock-screen attempt lifecycle and the transient card | `LockMachine` (`Agent/AgentSources/LockMachine.swift`) | [specs/unlock.md](specs/unlock.md) |
| Lock-screen HID & display monitor | `LockInputMonitorMachine` (`Sources/Shared/LockInputMonitorMachine.swift`) | [specs/unlock.md](specs/unlock.md) |
| Mac BLE central & GATT preparation | `BleLinkMachine` (`Sources/Shared/BleLinkMachine.swift`) | [PROTOCOL.md](PROTOCOL.md) |
| Mac single-request retry & key reload | `WatchRequestRetryMachine` (`Sources/Shared/WatchRequestRetryMachine.swift`) | [PROTOCOL.md](PROTOCOL.md) |
| Mac guided setup flow | `SetupStepMachine` (`Sources/Shared/SetupStepMachine.swift`) | [specs/mac-app.md](specs/mac-app.md) |
| Setup RSSI calibration & BLE exclusivity | `SetupCalibrationMachine` (`Sources/Shared/SetupCalibrationMachine.swift`) | [specs/range.md](specs/range.md), [specs/mac-app.md](specs/mac-app.md) |
| Mac pairing handshake | `MacPairingMachine` (`Sources/Shared/MacPairingMachine.swift`) | [specs/pairing.md](specs/pairing.md) |
| Mac login-link (`sc_auth` + rollback) | `LoginLinkMachine` (`Sources/Shared/LoginLinkMachine.swift`) | [specs/pairing.md](specs/pairing.md) |
| Mac Repair, Remove Watch & Uninstall | `MaintenanceMachine` (`Sources/Shared/MaintenanceMachine.swift`) | [specs/mac-app.md](specs/mac-app.md) |
| Watch pairing handshake | `PairingMachine` (`watch-app/.../PairingMachine.kt`) | [specs/pairing.md](specs/pairing.md) |
| Watch 15 s approval window | `ApprovalWindowMachine` (`watch-app/.../ApprovalWindowMachine.kt`) | [specs/watch-app.md](specs/watch-app.md) |
| Watch BLE advertising & battery gating | `WatchAdvertisingMachine` (`watch-app/.../WatchAdvertisingMachine.kt`) | [specs/watch-app.md](specs/watch-app.md) |
| Watch UI navigation & permission chaining | `WatchNavMachine` (`watch-app/.../WatchNavMachine.kt`) | [specs/watch-app.md](specs/watch-app.md) |

## Battery rules

- **Mac:**
  - No connection on lock, on a dark wake or as a keepalive.
  - It connects on a display wake or input while locked.
  - It drops 3 s after unlocking, or after 30 s locked with no input.
- **Watch:**
  - No advertising while a Mac is connected, or while any gate (or Pause) would refuse.
  - Every gate change is an event; nothing polls.

## What v0 adds (`macos/` and `watch-app/`)

- **`WatchUnlock.app` (`macos/`):** bundles `WatchUnlockToken.appex` (`Contents/PlugIns/`). Its own executable is also the agent: launchd runs `WatchUnlock --agent` (MAC-21), registered as an `SMAppService` LaunchAgent via `Contents/Library/LaunchAgents/` when the app has a Team ID, otherwise as a user LaunchAgent from `~/Library/LaunchAgents/` (MAC-13). One program means one Accessibility entry, "WatchUnlock". The app also holds the menu bar item, guided setup (QR, Bluetooth pairing with silent 1 Hz RSSI calibration, login link, Accessibility monitor, Try it), one Settings pane with a Troubleshooting section, Uninstall, and the glass unlock toast (`UnlockToastPanel.swift`).
- **Watch app (`watch-app/`):** first-open onboarding and permission prompts, Home status line (WATCH-1, -4, -10), Pause toggle (`gate:paused`), `{Mac}` detail and Remove confirmation, pairing with `Replace {old Mac}?`, the `DESIGN.md §2` unlock haptic without an extra notification, `ApprovalWindowMachine` / `PairingMachine`, and `BootReceiver`.
