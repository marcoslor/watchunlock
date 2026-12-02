# WatchUnlock — Wear OS app (R3/R4/R5/R8 spike)

Minimal Wear OS app (Kotlin, `minSdk 33`, `compileSdk 36`) that holds the two
P-256 keys in the Android Keystore and serves sign/ECDH over a BLE GATT server.
It is the watch half of the "watch unlocks my Mac" setup.

## What it does

- Generates P-256 keys in `AndroidKeyStore` (see `Keys.kt`):

  | alias | purpose | notes |
  |---|---|---|
  | `watch-key-1` | SIGN (SHA-256/384/512) | message signing |
  | `watch-key-1-unlocked` | SIGN + `setUnlockedDeviceRequired(true)` | gating variant |
  | `watch-key-1-none` | SIGN, `DIGEST_NONE` | raw-digest signing (`NONEwithECDSA`) |
  | `watch-key-1-none-unlocked` | same + unlocked-required | gating variant |
  | `watch-key-2` | AGREE_KEY (ECDH) | wrap key |
  | `watch-key-2-unlocked` | AGREE_KEY + unlocked-required | gating variant |

- Runs a **foreground service** (type `connectedDevice`) with:
  - BLE GATT server advertising service UUID `8d53dc1d-1db7-4cd3-868b-8a527460aa84`
  - characteristics (all 128-bit, prefix `8d53dc1d-1db7-4cd3-868b-8a527460aa8X`):
    - `…aa85` public keys — READ (4 × 65-byte X9.63 points: key-1, key-2,
      key-1-unlocked, key-2-unlocked)
    - `…aa86` status — READ (`onBody, keyguard, bedtime, theater, batterySaver`)
    - `…aa87` sign request — WRITE (framed `[variant][32-byte digest]`)
    - `…aa88` sign response — READ (framed `[variant][DER signature]`)
    - `…aa89` ECDH request — WRITE (framed `[variant][65-byte peer point]`)
    - `…aa8a` ECDH response — READ (framed `[variant][32-byte raw secret]`)
  - Note: the request/response model is **write-then-read** (no
    INDICATE/NOTIFY): on this Samsung/Wear OS build, characteristic discovery of
    an INDICATE characteristic returned CBATT "attribute not found".
- Gates every sign/ECDH request on `Gates.kt`: on-body (sensor type 34),
  keyguard-locked, bedtime (`setting_bedtime_mode_running_state`),
  theater (`theater_mode_on`), battery saver. Decisions and latencies are logged
  under the `WatchUnlock` tag.
- **Message framing** (`Framing.kt`) is protocol v4: a 36-byte header
  `["WU" | version 4 | type | counter(8, ms BE) | ts(8, ms BE) | IV(12) | ctLen(4 BE)]`
  + AES-256-GCM ciphertext and tag. Requests use K_m2w, replies K_w2m; the AAD
  is `frame[0..<20] || requestCounter(8)`. Sizes are exact, lengths are read
  unsigned and the whole frame is at most 512 bytes; malformed frames are
  refused without throwing. The three pairing messages keep the unauthenticated
  v2-style 56-byte layout.

## Build

Requires JDK 17 (`JAVA_HOME=/opt/homebrew/opt/openjdk@17`) and the Gradle
wrapper (cached Gradle 8.13). Android SDK is read from `local.properties`.

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@17
export PATH="$JAVA_HOME/bin:$PATH"
./gradlew assembleRelease   # R8-optimised; assembleDebug is far slower on the watch
```

APK: `app/build/outputs/apk/release/app-release.apk` (signed with the debug key unless `WATCHUNLOCK_KEYSTORE` is set)

## Install / permissions

```sh
WATCH=<the watch serial from adb devices>
adb -s "$WATCH" install -r app/build/outputs/apk/release/app-release.apk
adb -s "$WATCH" shell pm grant io.github.marcoslor.watchunlock android.permission.BLUETOOTH_CONNECT
adb -s "$WATCH" shell pm grant io.github.marcoslor.watchunlock android.permission.BLUETOOTH_ADVERTISE
adb -s "$WATCH" shell pm grant io.github.marcoslor.watchunlock android.permission.BLUETOOTH_SCAN
adb -s "$WATCH" shell pm grant io.github.marcoslor.watchunlock android.permission.POST_NOTIFICATIONS
```

Start the service (same as tapping "Start link service" in the app):

```sh
adb -s "$WATCH" shell am start-foreground-service \
  -a io.github.marcoslor.watchunlock.START io.github.marcoslor.watchunlock/.WatchUnlockService
```

## Self-test (R5/R8)

```sh
adb -s "$WATCH" shell am startservice \
  -a io.github.marcoslor.watchunlock.SELFTEST io.github.marcoslor.watchunlock/.WatchUnlockService
adb -s "$WATCH" logcat -d -s WatchUnlockSelfTest:*
```

It logs the gate snapshot, the raw `Settings.Global` values, then
signMessage / signDigest / ECDH per key variant (PASS/FAIL + latency).

Screen-off test: `adb shell input keyevent KEYCODE_SLEEP` (watch reports
`mWakefulness=Dozing`), then re-run the self-test.

Off-wrist test: `./off-wrist-test.sh` (asks you to physically remove the watch).

## Notes / findings

- `setUnlockedDeviceRequired(true)` keys keep working with the screen **off**
  while the watch is on the wrist (the device stays unlocked); they are expected
  to fail once Wear OS locks the watch after it is taken off.
- `NONEwithECDSA` (raw digest) needs a key generated with `DIGEST_NONE`; a key
  generated only for SHA-256/384/512 throws `InvalidKeyException`.
- The service is idempotent about GATT setup (`bleStarted` guard); re-adding the
  service on every `onStartCommand` produced duplicate services and broke
  discovery.

## Protocol v4 (2026-11-17): one key per direction, strict parsing, replay

- **Every request except pairing must decrypt and be fresh** (`RequestAuth.kt`):
  - AES-256-GCM with K_m2w (decrypt-only keystore key); the AAD names the request's own counter
  - the counter is higher than the last accepted and has its top bit clear, persisted in app-private `SharedPreferences`
  - |Δt| ≤ 5 s

  Otherwise the reply is an encrypted `auth:<reason>` error when paired. Reasons: `decrypt`, `replay`, `stale`, `future`, `version`, `not-paired`, `internal:counter`. Malformed writes get the legacy unauthenticated `ERROR "bad-frame"`; no exception escapes the GATT handler.
- **Requests all go through the request characteristics** (`…aa87`→`…aa88`, and `…aa89`→`…aa8a` for ECDH), dispatched by frame type:
  - `PING` 7: no gates
  - `PUBLIC_KEYS` 1: no gates
  - `SIGN` 2: gated
  - `ECDH` 3: gated
  - `APPROVE` 6: gated, plus RSSI ≥ −80 dBm; vibrates and posts "Unlocking <Mac>"

  The read characteristics `…aa85`/`…aa86` now return `auth:required`.
- **Keys used:** `watch-key-1-none-unlocked` (sign) and `watch-key-2-unlocked` (ECDH). Both are `setUnlockedDeviceRequired(true)`.
- **Pairing:**
  1. Tap **Pair a Mac**, or run `adb shell am start -a io.github.marcoslor.watchunlock.PAIR -n io.github.marcoslor.watchunlock/.MainActivity`. This opens a 120 s window.
  2. On the Mac, run `WatchUnlockAgent --pair`.
  3. Compare the 6-digit codes and tap ✓ on the watch.

  K_m2w goes into Keystore as `watch-key-m2w` (decrypt-only) and K_w2m as `watch-key-w2m` (encrypt-only), both AES-256-GCM and non-exportable; K_mac confirms PAIR_FINISH and is not stored. The v3 `watch-session-key` alias is deleted. A new pairing resets both counters; there is no v3 migration. The PAIR_HELLO reply also carries the watch's name. On the watch, {Mac}, **Remove** deletes both keys and resets the counters.
- **Unit tests:** `./gradlew testDebugUnitTest` (`ProtocolTest`, `ProtocolV4Test`). Cross-checks against the Mac's Swift vectors: K_m2w/K_w2m derivation, request/reply frame bytes, reflection, tamper, truncation and hostile lengths, wrong-key/replay/reorder/top-bit/stale/future/version/not-paired rejections, restart persistence, counter-save failure, pairing commit, code, HKDF and ECDH.
