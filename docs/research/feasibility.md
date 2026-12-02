# Watch Unlock — design & feasibility plan

> **Historical (2026-11-15).** The feasibility plan and risk register this project started from. The results are in [spike-results.md](spike-results.md), and the current design is in [../ARCHITECTURE.md](../ARCHITECTURE.md).

Goal: Apple-Watch-style "press a key, Mac unlocks" with a Wear OS watch (test device: Galaxy Watch SM-R955F, Wear OS / Android 16, API 36). The private keys live only on the watch.

## What is already proven (smartcard-poc/, macOS 26.3, 2026-11-15)

- A persistent CryptoTokenKit token, ad-hoc signed and sandboxed, loads, shows up as a smart card and pairs with `sc_auth`.
- The lock screen shows a "PIN" field, but the token ignores the PIN. `Helper/pinhelper` types `x`⏎ on the first key press while locked.
- Unlock path: `signData` on **key-1** (P-256 ECDSA, login) plus `performKeyExchange` on **key-2** (P-256 ECDH, the key-management "wrap" key that unlocks the login keychain). That's about 1.5 s from key press to desktop, with no password and no keychain prompt.
- Today both keys are **software keys on the Mac** (`LocalSigner`). Everything below is about moving them to the watch.

## Target architecture

```
 lock screen ──(key press)──► pinhelper ──ask──► Agent ══BLE══► Watch app
      │                          │ approved?         ▲            (Keystore keys,
      │◄──── types "x"⏎ ─────────┘                   │             gates: on-wrist,
      ▼                                              │             unlocked, not bedtime)
 authorizationhost ─► ctkd ─► Token extension ──XPC──┘
                         sign(key-1) / ECDH(key-2) forwarded to the watch
```

- **Token extension** (sandboxed, runs as the user): `RemoteSigner` becomes an XPC client of the Agent. It holds no keys.
- **Agent** (LaunchAgent, user session, keeps running while locked): owns CoreBluetooth and the watch session, and serves XPC to the extension and pinhelper. pinhelper eventually merges into the Agent.
- **Watch app**: a foreground service running a BLE GATT server. Keys live in Android Keystore, with ops `SIGN` (key-1) and `AGREE_KEY` (key-2). Every request is gated on: on-wrist, device unlocked, not bedtime/theater mode. Haptic + "Unlocked <Mac>" notification.
- **Pairing (bootstrap)**: the Mac shows a 6-digit code and the watch confirms it. An ECDH channel key is derived (a separate Keystore key). Every BLE request is MACed, carries a nonce, and expires after a short time. The watch generates key-1 and key-2. The Mac gets only the public keys and builds the certificates, with the watch signing the TBS through key-1.

## Risk register — ordered by "could kill the project"

| # | Risk (kill condition) | Cheap experiment | Pass criterion |
|---|---|---|---|
| R1 | **Lock-screen timeout**: authorizationhost/ctkd gives up if `signData`/`performKeyExchange` take as long as a BLE round trip. | Configurable artificial delay inside `LocalSigner` (from `configurationData`), then a lock-screen unlock at 250 / 1000 / 3000 / 8000 ms. | Unlock still succeeds at ≥ 1000 ms per op. |
| R2 | **Sandboxed token extension can't reach a user agent** (Mach lookup denied by the sandbox), or it can't while the screen is locked. | Agent (LaunchAgent) with an NSXPC Mach service. The extension's `RemoteSigner` calls it. Try an app-group-prefixed service name first, then a `temporary-exception.mach-lookup.global-name` entitlement. Drive it outside the lock screen with a test client that signs through the token's keychain key (`SecItemCopyMatching` with `kSecAttrTokenID`). | Signature produced by the Agent arrives via the extension, both unlocked and (later) at the lock screen. |
| R3 | **Mac BLE unusable at unlock time**: a LaunchAgent can't get Bluetooth permission (TCC), or reconnecting after display sleep or system sleep takes many seconds. | Agent as a CoreBluetooth central connecting to the watch's GATT service. Measure connect + one request round trip: cold, connected-idle, after display sleep, after system sleep. | Request round trip ≤ 300 ms when connected. Reconnect after wake ≤ 1.5 s. |
| R4 | **Wear OS kills or throttles the GATT server** with the screen off (Doze, One UI battery management), or advertising stops. | Foreground service (`connectedDevice`) with a GATT server + advertising. Mac polls once a minute for ≥ 2 h with the watch screen off on the wrist. Log success and latency. | ≥ 99 % success, no manual app reopen. |
| R5 | **Keystore gating breaks the UX**: `setUnlockedDeviceRequired(true)` keys refuse to work while the watch screen is off on the wrist (Wear OS may count that as "locked"), or `AGREE_KEY` isn't supported. | Generate P-256 SIGN + AGREE_KEY keys, with and without UnlockedDeviceRequired. Sign/ECDH with: screen on, screen off on wrist, off wrist. | Ops work with the screen off on the wrist and fail off the wrist (either through Keystore or the app's own off-body gate). |
| R6 | **ECDH output format mismatch**: macOS `performKeyExchange` expects the raw shared secret for `ecdhKeyExchangeStandard` (with the X9.63 KDF variants done how?), while Android `KeyAgreement` returns the raw secret only. | Log the exact `TKTokenKeyAlgorithm` asked for at unlock (it was `ECDH:KDFX963:SHA512` during pairing). Implement the KDF on the Mac around the raw remote secret, and check it against `SecKeyCopyKeyExchangeResult` with a local key. | Byte-identical output to the local software path for the same key and peer. |
| R7 | **End-to-end latency** (key press → approval → type → sign → ECDH) feels slow. | Timestamps across all hops once R2–R5 pass. | ≤ 2.5 s, key press to desktop. |
| R8 | Bedtime/theater state isn't readable by a normal app (Shizuku would then be needed). | `Settings.Global` read of `setting_bedtime_mode_running_state`, `theater_mode_on` from the app. The off-body sensor (type 34) has no permission requirement. | Readable without Shizuku, or documented fallback. |

Lower risk / deferred: relay attacks (RSSI only; accepted for v1), distribution signing (Developer ID + notarization), merging pinhelper into the Agent, polish.

## Safety rules (always)

- While a card is **paired and registered** and pinhelper (or anything that types) is running, **any key press unlocks the Mac**. Never leave that state unattended. After any test: stop typing helpers and run `SmartCardPoc --deactivate` (removes the token, **keeps** keys). `--remove` **deletes the keys**, which then needs a new sudo pairing.
- Login/auth changes (`sc_auth pair/unpair`, `sudo`, `/etc/pam.d`, authorizationdb) and lock-screen tests are run only by the user or the parent session, never by delegated agents.
