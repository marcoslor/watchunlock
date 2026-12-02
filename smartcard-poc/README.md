# SmartCardPoc — does a PIN-less CryptoTokenKit token still show a lock-screen PIN field?

A minimal macOS proof-of-concept for one question:

> If a CryptoTokenKit smart-card token never asks for a PIN, does the macOS lock
> screen still show a PIN field when you unlock with it — or does it unlock with
> no typing?

The eventual product is "unlock the Mac with an Android watch" via a *virtual
smart card*: a token extension whose signing is forwarded over Bluetooth LE to
the watch. This POC builds **only the token side**, with a local software key
standing in for the watch, so we can observe how macOS treats a token that
requires no authentication. There is **no Bluetooth, no watch, no network, and
no third-party dependency** anywhere in this POC.

**Important:** this POC does not run any of the authentication-touching steps
(`sc_auth pair`, `sudo`, `pam.d` edits, etc.). Those are documented below for
*you* to run. I only built it and documented it.

---

## 1. What was built

```
smartcard-poc/
├── build.sh                         # command-line build (xcodebuild)
├── SmartCardPoc.xcodeproj/          # hand-written project (2 targets)
├── App/
│   ├── Info.plist                   # host app
│   └── SmartCardPoc.entitlements    # app group (inert without a profile)
├── Extension/
│   ├── Info.plist                   # token extension (com.apple.ctk-tokens)
│   └── SmartCardPocToken.entitlements
└── Sources/
    ├── Shared/
    │   ├── TokenConstants.swift     # class ID, instance ID, object IDs, subsystem
    │   ├── RemoteSigner.swift       # ★ the seam — swap for BLE later
    │   └── KeyStore.swift           # shared storage for the software key
    ├── App/
    │   ├── SmartCardPocApp.swift    # SwiftUI app entry
    │   ├── ContentView.swift        # UI + AppModel (generate/register/remove)
    │   ├── TokenRegistrar.swift     # TKTokenDriver.Configuration registration
    │   ├── KeyGenerator.swift       # RSA-2048 key pair
    │   └── CertBuilder.swift        # self-signed X.509 (hand-rolled DER)
    └── Extension/
        ├── TokenDriver.swift        # TKTokenDriver + delegate
        ├── Token.swift              # TKToken + delegate
        └── TokenSession.swift       # TKTokenSession + delegate ("no PIN" lives here)
```

### The seam (to become the Bluetooth call)

`Sources/Shared/RemoteSigner.swift` defines:

```swift
protocol RemoteSigner {
    func sign(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data
    func decrypt(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data
}
```

`LocalSigner` is the software implementation. Every `signData` / `decryptData`
callback in `TokenSession` goes through this protocol and nothing else. To
forward to the watch, implement `RemoteSigner` with a BLE client and return it
from `Token.createSession(_:)` instead of `LocalSigner`. No other code changes.

---

## 2. The "no PIN" configuration (the crux)

macOS authenticates a token through two independent things, and we set both to
"no authentication":

**a) The key's operation constraints (`TokenRegistrar.swift`)**

`TKTokenKeychainKey.constraints` maps each `TKTokenOperation` to a
`TKTokenOperationConstraint`. Apple documents the constraint value `true` as:

> the operation is always allowed without any authentication needed

So we declare the private-key operations as constraint `true`:

```swift
keyItem.constraints = [
    NSNumber(value: TKTokenOperation.signData.rawValue): true,
    NSNumber(value: TKTokenOperation.decryptData.rawValue): true,
    NSNumber(value: TKTokenOperation.performKeyExchange.rawValue): false,
]
```

**b) The session's `beginAuthForOperation` (`TokenSession.swift`)**

When the system needs authentication for a constraint, it calls
`tokenSession(_:beginAuthForOperation:constraint:error:)`. To *require* a PIN, a
token returns a `TKTokenPasswordAuthOperation` (or
`TKTokenSmartCardPINAuthOperation`) and macOS shows a PIN field. The header
contract is explicit about the opposite case:

> When no authentication is actually needed … return instance of
> `TKTokenAuthOperation` class instead of any specific subclass.

So we return a bare `TKTokenAuthOperation()` unconditionally:

```swift
func tokenSession(_ session: TKTokenSession,
                  beginAuthForOperation operation: TKTokenOperation,
                  constraint: Any,
                  error: AutoreleasingUnsafeMutablePointer<NSError?>?) -> TKTokenAuthOperation? {
    log.info("beginAuthForOperation … -> bare TKTokenAuthOperation (no PIN)")
    return TKTokenAuthOperation()
}
```

Together these say: the operations are always allowed, and even if the system
asks to begin auth, the token answers "already authenticated, nothing needed".
No `TKTokenPasswordAuthOperation` / `TKTokenSmartCardPINAuthOperation` is ever
created.

---

## 3. Why RSA-2048 (not P-256)

Apple's "Authenticating Users with a Cryptographic Token" lists the key
requirements:

- **Login authentication** needs a key that can **sign** (EC X9.62, or RSA
  PSS / PKCS1v15).
- **Keychain unlock** additionally needs either an **EC key doing ECDH key
  exchange** or an **RSA key doing OAEP-SHA256 decryption**.

The catch: `SecKeyCreateKeyExchangeData` (ECDH) is **not available on macOS**
(it is iOS-only). So a P-256 software key could satisfy login (ECDSA signing)
but could never satisfy the keychain-unlock path. RSA-2048 satisfies both login
(signing) and keychain unlock (OAEP decrypt) using only macOS-available APIs, so
we use RSA-2048 with `canSign = true`, `canDecrypt = true`,
`canPerformKeyExchange = false`.

---

## 4. Build

```sh
cd smartcard-poc
./build.sh
```

Outputs:

- `build/Debug/SmartCardPoc.app`
- `…/Contents/PlugIns/SmartCardPocToken.appex` (embedded token extension)

`build.sh` uses `xcodebuild`. It does **not** need XcodeGen.

### Code signing

The agent and the token extension must carry the **same signing certificate**
(UNLOCK-18, -19). Each side hashes the leaf certificate of its own signature
and requires `identifier "<the other's id>" and certificate leaf = H"<hash>"`
of its peer, so only a binary signed with that certificate gets through. An
ad-hoc signature has no certificate. `macos/build.sh` (the product build)
then pins the token's cdhash in the agent's Info.plist before signing the
agent, and each side requires the other's exact cdhash instead (UNLOCK-18,
-19; docs/THREAT-MODEL.md "Ad hoc builds"). This POC's `build.sh` doesn't
pin: an ad-hoc agent built here refuses every caller, and an ad-hoc token
never connects.

- `Agent/build-agent.sh` signs `WatchUnlockAgent.app` with
  `"WatchUnlock Local Signing"` when that identity is in the keychain.
- `build.sh` builds the app and the extension ad hoc (xcodebuild's Manual
  signing for macOS wants a provisioning profile), then re-signs the extension
  and then the app with the same identity and their own entitlements.
- Without the identity, everything stays ad hoc, `build.sh` prints a warning,
  and the agent refuses the token. Check with `codesign -dv` on the app, the
  `.appex` and the agent.

**Rebuild both together.** A new agent with an old ad-hoc token, or the
reverse, refuses the connection: the lock screen then falls back to Touch ID
and the password. Whether a token signed by the self-signed identity still
loads at the lock screen is a maintainer check (ROADMAP P1).

---

## 5. Install (you run these)

```sh
cp -R build/Debug/SmartCardPoc.app /Applications/
open /Applications/SmartCardPoc.app
```

Then click **Generate / Register token**. This:

1. Generates (or loads) the RSA-2048 key + self-signed certificate and stores
   them under `~/Library/Application Support/SmartCardPoc/` (or the app-group
   container if a profile provisions it — see `KeyStore.swift`).
2. Registers the persistent token configuration via
   `TKTokenDriver.Configuration` / `TKToken.Configuration`.
3. Shows the certificate's **SHA-1 fingerprint** and the raw hex form used by
   `sc_auth pair -h`.

The token configuration is persistent: it survives app quit and reboot until
removed.

> **If the app reports "No driver configuration …",** the extension hasn't been
> registered yet. Launch the app from `/Applications` once, wait a moment, then
> click again. If it still fails, try launching the binary once as the security
> agent (needs `sudo`, which you run):
> `sudo -u _securityagent /Applications/SmartCardPoc.app/Contents/MacOS/SmartCardPoc`

---

## 6. Verify the token is visible

```sh
pluginkit -m -p com.apple.ctk-tokens          # is our extension listed?
security list-smartcards                        # (smart-card view — see caveat below)
sc_auth identities                              # (smart-card view — see caveat below)
security find-certificate -a -c "SmartCardPoc Auth"   # keychain view of the cert
```

Read the extension's own logs (every sign/decrypt call is logged):

```sh
log stream --predicate 'subsystem == "io.github.marcoslor.watchunlock.token"' --level debug
```

> **Caveat (important):** a *persistent* token (`TKTokenDriver.Configuration`)
> is documented by Apple as **per-user and unavailable until after login**, so
> it is **not expected to appear in `security list-smartcards` or
> `sc_auth identities`**, which list *smart-card* tokens. See §9 for what this
> means for the test.

---

## 7. The test (you run this)

```sh
sc_auth pair -u "$USER" -h <HEX-HASH-FROM-APP>
```

Lock the screen (Apple menu → Lock Screen, or `pmset displaysleepnow` / Ctrl-Cmd-Q),
then wake it and record which of these happens:

- a **PIN/password field appears** and you must type something, or
- it **unlocks with zero typing**, or
- it **fails** (no identity offered / error).

While the lock screen is up, watch the extension log stream from §6 to see
whether macOS actually reaches the token (`signData` / `decryptData` /
`beginAuthForOperation`).

Expected outcome per prior art is recorded in §9. **Only your run settles it
for your macOS build.**

---

## 8. Rollback (you run this)

```sh
# 1. Unpair the token from the user:
sc_auth unpair -u "$USER" -h <HEX-HASH>

# 2. Remove the token configuration (also available as the app's "Remove token" button):
open /Applications/SmartCardPoc.app   # → click "Remove token"

# 3. Delete the app:
rm -rf /Applications/SmartCardPoc.app
rm -rf ~/Library/Application\ Support/SmartCardPoc
```

Password login keeps working throughout, because no smart-card-**only** policy
(`enforceSmartCard`, etc.) is ever set — pairing only *adds* the card as an
additional factor, it does not disable the password.

---

## 9. What I verified vs. what's untested — and the two big uncertainties

### Verified (by me, without installing or touching auth)

- The project **builds** (`xcodebuild`, `BUILD SUCCEEDED`) as an app + embedded
  `com.apple.ctk-tokens` extension.
- The extension `Info.plist` resolves correctly:
  `NSExtensionPointIdentifier = com.apple.ctk-tokens`,
  `com.apple.ctk.class-id = io.github.marcoslor.watchunlock.token`,
  `com.apple.ctk.driver-class = SmartCardPocToken.TokenDriver`.
- The hand-rolled self-signed RSA certificate is a valid X.509 cert
  (`SecCertificateCreateWithData` accepts it, and `openssl x509` parses
  subject/issuer/serial/fingerprint).
- The "no PIN" code compiles against the exact Swift signatures of
  `TKTokenSessionDelegate` / `TKTokenDriverDelegate` / `TKTokenDelegate`
  (confirmed against the SDK, including the Swift-3 renames like
  `createSession(_:)` and `tokenSession(_:supports:keyObjectID:algorithm:)`).
- `pluginkit -m -p com.apple.ctk-tokens` currently lists only the system tokens
  (PlatformSSO, pivtoken, ctkcard) — ours is not listed because it is not
  installed.

### Untested (requires install/launch/pair — you run)

- Whether `pluginkit` accepts the **ad-hoc**-signed extension.
- Whether the token appears to `sc_auth` / `security list-smartcards`.
- Whether the lock screen reaches the token's sign/decrypt callback.
- The actual PIN-field behaviour.

### Uncertainty #1 — a plain persistent token likely never reaches the lock screen

Apple's CryptoTokenKit overview describes *persistent* tokens as per-user and
unavailable until after login. The login/lock screen authenticates against
**smart-card** tokens. So the test as written (`sc_auth pair` + lock screen)
will probably fail at "token not in `sc_auth identities`", **not** at "a PIN
field appeared". To actually exercise the lock screen, the extension must
present a **`TKSmartCardToken`**, using the "virtual smart card" pattern (the
twocanoes *Gate* project does exactly this for Secure-Enclave login):

- subclass `TKSmartCardTokenDriver` / `TKSmartCardToken` /
  `TKSmartCardTokenSession` instead of the plain `TKToken*` classes;
- in `tokenDriver(_:tokenFor:)`, return a `TKSmartCardToken` wrapping a bare
  `TKSmartCard` (no physical reader);
- keep the same `com.apple.ctk.driver-class` + `com.apple.ctk.class-id` plist
  keys.

The "no PIN" logic (§2) is identical in that variant; only the superclasses
change. I did **not** build this variant (the task specified the plain
persistent token), but it is the likely necessary next step to run the lock
screen test at all.

### Uncertainty #2 — the answer is probably "a PIN field still appears"

Independent prior art (the [UltraWideLock "PINless proximity unlock on macOS
26"](https://ultrawidelock.com/docs/uwb-mac-login.html) write-up, macOS 26.4)
reports, with SDK-contract citations and unified-log observation, that:

> A `TKTokenOperationConstraint` value of boolean `true` makes the private-key
> operation available without token authentication, **but does not remove the
> login mechanism's separate requirement for a credential value** … LoginWindow
> still requires credential submission before the slot-9A signature callback is
> reached.

The system login mechanism (`TKAuthMechanismLogin`) requires a non-empty
authorization-context value before it even asks the token to sign, and it
writes token login data back to that same slot. This matches Apple's own model
of smart-card login as two-factor (possession + PIN), and Apple Watch Auto
Unlock is a separate, private, Apple-only path (no public third-party API).
Apple documents **no** smart-card preference that removes the PIN field.

So the expected answer to this POC's question is: **the lock screen still shows
a credential field; a zero-tap unlock is not achievable through a CryptoTokenKit
token alone.** This is prior art + documentation, not my test result — your run
is what confirms it on your machine.

### Other explicit API uncertainties

- **ECDH key exchange is unavailable on macOS** for software keys
  (`SecKeyCreateKeyExchangeData` is iOS-only), so a keychain-unlock via EC key
  agreement is not expressible in a macOS token extension with a software key.
  (RSA OAEP decrypt is the macOS-available alternative — hence RSA-2048 here.)
- The exact hash string `sc_auth pair -h` wants (SHA-1 of the certificate, with
  or without colons / case) is best taken from `security list-smartcards` /
  `sc_auth identities` output rather than assumed; the app shows SHA-1 of the
  DER certificate in both colon-separated and raw-hex forms.
- Whether an ad-hoc-signed extension registers with `pluginkit` is unverified.

---

## 10. Optional second test — `sudo` through `pam_smartcard` (documented only)

*Not run here. This requires editing `/etc/pam.d`, which this POC leaves to you,
and you must revert it.*

1. Create/edit `/etc/pam.d/sudo_local` and add:

   ```
   auth       sufficient     pam_smartcard.so
   ```

2. Test: `sudo -k; sudo true` — with the token paired, macOS should accept the
   smart card (or prompt for it) instead of the password.

3. Revert by removing that line (or deleting the file). **Do not leave it in
   place**, and do not edit the main `/etc/pam.d/sudo` file.

(Cross-check the exact line against Apple's current "Use smart cards on Mac"
deployment guide before relying on it.)

## 10. Review notes (added after the first build)

- **The extension is now sandboxed** (`com.apple.security.app-sandbox`). macOS app extensions generally must be sandboxed or pluginkit won't load them.
- **The private key reaches the extension through `TKToken.Configuration.configurationData`**, which the host app sets when it registers the token. The sandboxed extension can't read the host app's `~/Library/Application Support` file, and an app-group container needs a provisioning profile. This is POC-only: the real product stores no key on the Mac.
- **Uncertainty #1 is probably overstated for the lock screen.** Persistent tokens are per-user, but the lock screen runs inside your logged-in session, so the token should be available there. Twocanoes' Gate sample (2020, also a persistent-token design) claims screen saver and sudo authentication. It is more likely to matter at the login window after logout, which Auto Unlock doesn't cover either.
- **If a PIN field appears (the expected outcome per UltraWideLock's 26.4 notes):** the token ignores the PIN entirely, so type any character and press Enter. If that unlocks *only* when the token signs, you have learned something useful. A helper could then type a throwaway, non-secret PIN, and the watch's signature would be what actually authorizes the unlock, not a stored password. Use a test account for this, not your main one.

## 11. Test results (macOS 26, 2026-11-15)

- The ad-hoc-signed extension **loads** (pluginkit lists it). The persistent token **shows up as a smart card** (`sc_auth identities`, `security list-smartcards`), so Uncertainty #1 does not apply to the lock screen.
- Bug fixed: the session delegate methods had the wrong Swift signatures, so they compiled to the wrong selectors and CryptoTokenKit reported "does not implement sign". They are now pinned to their exact `@objc(...)` selectors.
- `sc_auth pair` succeeded, but said **"No suitable key was found"** for the login keychain unlock key. RSA sign + decrypt isn't enough for that step. Next step: add a P-256 key-exchange key. (Correction to §9: `SecKeyCopyKeyExchangeResult` *is* available on macOS.)
- Lock screen: the field placeholder changed to **"PIN"** ("Touch ID or Enter PIN"). Touch ID still worked.
- Typing **`x` + Enter** made authorizationhost run `builtin:authenticate`, and the token's `signData` was called with **no PIN check**. A second prompt followed about 4 s later, very likely the login-keychain password prompt (the missing unlock key above). The unlock completed after the password was entered there.
- **Security note:** while paired, any PIN unlocks the Mac. The token was removed and the plug-in disabled after the test (`--remove`, `pluginkit -e ignore`). The pairing record is orphaned but harmless. Remove it with `sudo sc_auth unpair -u "$USER" -h <old hash>`.

## 12. Hands-free unlock: working (2026-11-15)

Changes since §11:
- **Two identities on the card**, like PIV: a login key (`key-1`, P-256, ECDSA sign only) and a **key-management "wrap" key** (`key-2`, P-256, ECIES decrypt + ECDH, cert KeyUsage = keyAgreement). `ctkbind` (which `sc_auth pair` runs) only stores the login-keychain unlock key when it finds a *separate* wrap key. With one combined key it said "No suitable key". `supportsOperation` answers per key.
- Both keys go to the extension as a plist in `configurationData`, and the session routes each call by `keyObjectID`.
- **`Helper/pinhelper`** (**UNSAFE — do not use; superseded by the Agent's watch-gated typing, §13**): when the screen is locked and the HID idle timer drops back to ~0 (a real key press), it types the throwaway PIN `x` + Return with CGEvents (needs Accessibility). `--sleep-on-lock` turns the display off 3 s after locking. Note: `NSWorkspace.screensDidWakeNotification` is **not delivered while locked**, so it can't be the trigger.
- App: `--deactivate` removes the token config but keeps the keys (`--register` restores the same card).

Result: lock → display off → press Shift → the helper types `x`⏎ → `signData key-1` + `performKeyExchange key-2` → **unlocked about 1.5 s after the key press, with no password and no keychain prompt.**

**Security:** with the card active and the helper running, *any* key press unlocks the Mac. In the product, `pinhelper` must only type after the watch approves (on wrist, unlocked, close by, not in bedtime mode), and `RemoteSigner` must forward the signatures to the watch, so the card can't sign without it.

Current state: the helper is stopped and the keys are deleted (`--remove`), so no card is present. The pairing record `<hash>` is orphaned and harmless. Clean it up with `sudo sc_auth unpair -u "$USER" -h <old hash>`.

## 13. Watch-gated unlock, transport auth, hygiene (2026-11-16)

> **`Helper/pinhelper` is UNSAFE.** It types the throwaway PIN on *any* key
> press while locked, with no watch check. With a paired, active card that means
> anyone at the keyboard unlocks the Mac. It's kept only as a historical
> reference. Don't run it. The Agent's `LockWatcher` replaces it.

### Watch-gated typing (Agent `LockWatcher`)
- Same trigger as pinhelper: the HID idle timer drops to ~0 after ≥1.5 s of quiet while `com.apple.screenIsLocked` is active.
- The Agent then sends an authenticated **`APPROVE`** request (frame type 6, payload `rssi:int8 || macName`). The RSSI is read by the Mac (`readRSSI`).
- The watch runs its gates: on-body (sensor 34), keyguard unlocked, not bedtime, not theater, not battery saver, and RSSI ≥ −80 dBm. It then vibrates, posts **"Unlocking <Mac>"**, and replies with an authenticated `[1]`.
- Only then, at least 0.9 s after the key press, does the Agent add the card and type. It re-checks the typing mode right before typing.
- **Transient card (2026-12-02, UNLOCK-26, -27).** A permanently registered card makes the lock screen, every admin prompt and `sudo` ask for the card's PIN and refuse the account password. So the card is absent by default:
  - The Agent runs `WatchUnlock --card-on` only for an approved attempt, right before typing. It waits up to 3 s (about 100 ms polls, by wall clock) for loginwindow's secure field, found by walking loginwindow's windows rather than through focus, to switch its placeholder (Password → PIN), checks the typing target (UNLOCK-24), then types `x`, Delete, waits 100 ms, and presses Return: an empty PIN. If focus is on another loginwindow element, it types `x` alone and presses Delete and Return only once that `x` sits alone in the secure field (UNLOCK-25). The watch's signature is what authenticates.
  - `x` because loginwindow hides the field once the card is in, and only a character key reveals it cleanly. Return or an arrow key first presses the password help button (the reset-password panel).
  - It runs `WatchUnlock --card-off` on unlock, whenever an attempt ends, 7 s after typing with no unlock (SIGN and ECDH through the watch can each take 3 s), and when the Agent starts. `WatchUnlock --card-status` prints the state and changes nothing.
  - `LockMachine` emits these as `insertCard` / `removeCard` actions; `Tests/run-card-check.sh` checks every transition.
- The toast and the unlock count follow a watch SIGN only: the Agent counts an unlock as the watch's only if the token's sign with key-1 went through the watch after typing (UNLOCK-28). A Touch ID or password unlock during an attempt counts nothing.
- **Typing mode**, read on every trigger from `~/Library/Application Support/SmartCardPoc/agent-typing.txt`:
  - `on`: approve, then type.
  - `dry-run`: approve, then log only.
  - anything else, or no file: **off** (the default).
- `WatchUnlockAgent --no-typing` hard-disables typing regardless of the file.
- Typing needs **Accessibility** for `Agent/build/WatchUnlockAgent.app` (the Agent logs `axTrusted=` at start).

### Transport authentication (protocol v4)
- **Framing:** 36-byte header with version byte 4, the sender's 64-bit counter, a timestamp, a 12-byte IV and a 4-byte unsigned ciphertext length. Requests are AES-256-GCM(K_m2w), replies AES-256-GCM(K_w2m), with AAD `frame[0..<20] || requestCounter(8)`. A reply is bound to its request's counter, and the Mac checks its type. Sizes are exact and capped at 512 bytes; malformed frames are refused without throwing. The three pairing messages keep the unauthenticated v2-style frame with its all-zero MAC field.
- **Watch** (`RequestAuth.kt`) rejects with an `auth:` error:
  - `version`: not a v4 frame
  - `not-paired`: no K_m2w
  - `decrypt`: the frame did not decrypt (bad key, tag or AAD)
  - `stale`/`future`: |Δt| > 5 s
  - `replay`: counter not higher than the last accepted, or top bit set (persisted across restarts)
  - `internal:counter`: the received counter could not be saved
- **Unauthenticated characteristics:** the public-key and status reads still return `auth:required`. A malformed write gets the legacy unauthenticated `ERROR "bad-frame"`.
- **Pairing** (`WatchUnlockAgent --pair` + watch app "Pair new Mac"): a commit/reveal ephemeral P-256 ECDH with a 6-digit SAS code. The watch commits to its key first, so a man in the middle can't grind the code. The user confirms the code on the watch, and the PAIR_FINISH confirmation is HMACed with K_mac (key confirmation). The watch's name travels in the PAIR_HELLO reply. A new pairing resets both sides' counters; there is no v3 migration.
  - Watch: K_m2w is imported into Android Keystore as a decrypt-only AES-256-GCM key (`watch-key-m2w`) and K_w2m as an encrypt-only key (`watch-key-w2m`), both non-exportable; the Keystore picks the IV on encrypt. The v3 `watch-session-key` alias is deleted.
  - Mac: K_m2w ‖ K_w2m is a 64-byte login-keychain item ("WatchUnlock paired watch channel keys"), created by the Agent binary, and cached in memory by the running Agent. Rolling counters live in `rolling-counters.bin` (0600) next to the other storage; the watch name in `watch-name.txt`.
- `WatchUnlockAgent --auth-test` sends a valid ping, a replay, a v2 frame, a wrong key, ±6 s timestamps and a tampered payload.
- `Tests/run-protocol-check.sh` compiles the Swift vectors into `$TMPDIR` and checks them against the Kotlin vectors; it never touches `build/`.

### Key gating
The protocol now uses only the `setUnlockedDeviceRequired(true)` keys: `watch-key-1-none-unlocked` (SIGN, DIGEST_NONE) and `watch-key-2-unlocked` (AGREE_KEY). New certificates mean a **new pairing hash**.

### `--keys-from-watch`
This now goes through the **Agent** over XPC, so only the Agent talks BLE and holds K:
1. It reads the public keys through an authenticated request.
2. The watch signs both certificate TBSes through `sign(key-1)`.
3. The app verifies the signature before registering.
4. It saves the public certs (`watch-certificate.der`, `watch-wrap-certificate.der`), writes `token-desired.txt=active`, and **deletes any leftover software private keys**.

### Hygiene
- In watch mode, `KeyStore.save*` refuses to write a private key. `--register --local-mode` switches back deliberately.
- `--deactivate` writes `token-desired.txt=inactive`.

### Registration repair
If ctkd drops the token config, the Agent re-registers it when it starts and on every screen lock. This happens only when the desired state is `active`. With the transient card, `--card-off` writes `inactive`, so outside an attempt this does nothing:
- It checks `com.apple.security.ctkd-db` → `tokens`.
- If our instance is missing, it runs `SmartCardPoc --ensure-registered`, which registers from the saved public certs (no BLE).
- `SmartCardPoc --is-registered` prints the current state.

### Latency
While locked, the Agent keeps the link up:
- It connects on lock, on display wake (`CGDisplayIsAsleep` edge), on system wake, on every key press, and every 20 s if the link dropped.
- It closes the link 60 s after unlock.
- **Connection interval:** neither side's public API can choose it. CoreBluetooth gives the central no connection-parameter API, and Android's `requestConnectionPriority` exists only for a GATT *client*, not for `BluetoothGattServer`. The interval stays whatever the OS negotiates.
- `WatchUnlockAgent --latency N` measures cold connect, ping, sign, ECDH, reconnect and approve.

### Lock-screen test (parent/user only)
`./real-unlock-test.sh`, then run the printed `sudo sc_auth …` commands yourself. Then lock and press a key. When you're done, run `./stop-test.sh`.
