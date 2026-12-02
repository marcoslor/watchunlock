# Protocol (version 4)

The wire between the Mac (BLE central) and the watch (GATT server). This file is the contract. The code follows it in `smartcard-poc/Sources/Shared/WatchProtocol.swift` and `watch-app/app/src/main/kotlin/io/github/marcoslor/watchunlock/Framing.kt`, `RequestAuth.kt`, `Pairing.kt` and `SessionKey.kt`. A wire change updates this file, both sides and the cross-language test vectors (`ProtocolTest.kt`, `ProtocolV4Test.kt`, `Tests/ProtocolCheck`) together, and bumps the version.

## What the wire promises

- **End to end.** After pairing, every request and reply is encrypted and authenticated with AES-256-GCM under keys that only the paired Mac and watch hold. Nothing in BLE (no bonding, no link-layer encryption) is trusted for this.
- **One key per direction.** The Mac encrypts with K_m2w and the watch with K_w2m. A frame sent back to the side that made it does not decrypt (no reflection).
- **No replay.** Every frame carries a persisted rolling counter that must go up, and a request must also be within ±5 s of the watch's clock. A recorded frame is refused, even after either side restarts.
- **A reply answers one request.** A reply's AAD names the counter of the request it answers, so it can't be moved to another request.
- **Malformed input is refused, never thrown.** Any length, version, type or size outside this page is refused before decryption, with no exception escaping the parser.
- **Not promised:** hiding that a Mac and a watch are talking, their names during pairing, frame sizes and timing, or anything against a relay that forwards the radio (THREAT-MODEL.md).

## Transport

GATT service `8d53dc1d-1db7-4cd3-868b-8a527460aa84`.

| Characteristic | UUID suffix | Use |
|---|---|---|
| Public keys | `…aa85` | v1 only. Since v3, a read answers `ERROR "auth:required"`. |
| Status | `…aa86` | v1 only. Same as above. |
| Sign request | `…aa87` | Write a frame. Every request type except ECDH goes here. |
| Sign response | `…aa88` | Read the reply to the last write on `…aa87`. |
| ECDH request | `…aa89` | Write an ECDH frame. |
| ECDH response | `…aa8a` | Read its reply. |

The watch dispatches on the frame's type, not on the characteristic.

## Keys (from pairing)

Pairing is unchanged up to Z. Both sides derive three keys from it:

```
salt = Nm ‖ Nw
K_m2w = HKDF-SHA256(Z, salt, info = "WU-m2w-v4" ‖ macPub ‖ watchPub, 32 bytes)      AES-256-GCM, Mac → watch
K_w2m = HKDF-SHA256(Z, salt, info = "WU-w2m-v4" ‖ macPub ‖ watchPub, 32 bytes)      AES-256-GCM, watch → Mac
K_mac = HKDF-SHA256(Z, salt, info = "WU-session-v1" ‖ macPub ‖ watchPub, 32 bytes)  PAIR_FINISH confirmation only
```

- **The watch** keeps the two AES keys in Android Keystore (GCM, no padding), each with a single purpose:
  - `watch-key-m2w`: decrypt only;
  - `watch-key-w2m`: encrypt only. The Keystore chooses the IV on encrypt, and that IV goes in the frame.
  The Keystore itself then refuses to encrypt with the Mac's key or decrypt with its own.
- **The Mac** keeps K_m2w ‖ K_w2m (64 bytes) in the login Keychain, in the slot that held the v3 key, which it replaces. It caches them in memory.
- **K_mac** is never stored: on the watch it lives only until the next PAIR_FINISH poll, and on the Mac only until the confirmation is checked.

## Frame

```
[0..1]   magic "WU"
[2]      version = 4
[3]      type
[4..11]  counter, big-endian: this sender's rolling counter
[12..19] timestamp, ms since the Unix epoch, big-endian
[20..31] IV, 12 bytes, chosen by the encrypting side (Keystore picks it on the watch)
[32..35] ciphertext length, big-endian, unsigned (payload length + 16)
[36..]   AES-256-GCM(K_dir, IV, plaintext = payload,
                      AAD = frame[0..<20] ‖ requestCounter(8))
```

- `K_dir` is K_m2w in a request and K_w2m in a reply.
- `requestCounter` is the request's own counter in a request, and the counter of the request it answers in a reply. A reply is thereby bound to its request.
- **Sizes.** A frame is exactly 36 + its ciphertext length bytes, with no trailing bytes. The ciphertext length is at least 16. The whole frame is at most 512 bytes. Anything else is malformed.
- Payloads are encrypted, including signatures, ECDH secrets and errors. The GATT characteristics need no BLE encryption.
- **Pairing frames.** The three pairing messages stay unauthenticated v2-style frames, as before: the 56-byte v2 header with its all-zero MAC field and version byte 2, followed by the plaintext payload. The same size rules apply: exactly 56 + payload length bytes, at most 512. PAIR_FINISH's confirmation is still an HMAC with K_mac on that layout. Pairing frames are exempt from the version rule below.
- **Errors.** An `ERROR` reply is itself encrypted when the watch is paired. An unpaired watch can only answer with the legacy unauthenticated `ERROR` frame. A malformed frame gets the legacy unauthenticated `ERROR "bad-frame"`, and nothing else happens.

## Rolling counters (replay)

- Each side keeps one 64-bit send counter per pairing. It starts at 1, goes up by one per frame sent, and is saved before the frame leaves. If it can't be saved, the frame is not sent.
- Each side keeps the highest counter it accepted from the other, saved before it acts on the frame. If it can't be saved, the frame is refused (`internal:counter`) and not acted on. A new pairing resets both counters.
- Counters stay below 2^63. A received counter with the top bit set is refused as `auth:replay`. A side whose send counter would reach 2^63 stops sending; that needs a new pairing, which never happens in practice.
- **The watch accepts a request only if all of these hold, in this order:**
  1. it is well-formed (Frame, "Sizes") and its version is 4;
  2. it decrypts with K_m2w, so the AAD and the tag check out;
  3. its counter is higher than the last one accepted;
  4. its timestamp is within ±5 s.
- **The Mac accepts a reply only if all of these hold:**
  1. it is well-formed and its version is 4;
  2. it decrypts with K_w2m, with the AAD naming the Mac's outstanding request;
  3. its counter is higher than the last reply accepted;
  4. its type is the request's type or `ERROR`.
- **Error codes:**

  | Code | Meaning |
  |---|---|
  | `bad-frame` | malformed (unauthenticated reply) |
  | `auth:decrypt` | the frame did not decrypt |
  | `auth:replay` | the counter was not higher than the last accepted, or had the top bit set |
  | `auth:stale`, `auth:future` | the timestamp was outside ±5 s |
  | `auth:version` | not a v4 frame |
  | `auth:not-paired` | no pairing |
  | `internal:counter` | the received counter could not be saved |

  An `ERROR` reply is itself encrypted when the watch is paired.
- **Persistence.** The counters survive a restart of either side, so a frame recorded before the restart is still refused:
  - the watch keeps them in app-private `SharedPreferences`, written synchronously with `commit()`;
  - the Mac keeps them in a 0600 file in `KeyStore.storageDirectory()`.

## Messages

| Type | Name | Request payload | Reply payload |
|---|---|---|---|
| 1 | PUBLIC_KEYS | empty | key-1 public key (65 bytes, X9.63) ‖ key-2 public key (65 bytes) |
| 2 | SIGN | `[0]` ‖ digest | `[0]` ‖ DER ECDSA signature by key-1 |
| 3 | ECDH | `[0]` ‖ peer public key (65 bytes) | `[0]` ‖ shared secret (32 bytes) from key-2 |
| 4 | STATUS | empty | gate snapshot: on body (0, 1, or 2 for unknown), keyguard, bedtime, … one byte each |
| 5 | ERROR | – | UTF-8 reason code (below) |
| 6 | APPROVE | RSSI (int8, as the Mac read it) ‖ Mac name (UTF-8) | `[1]` |
| 7 | PING | empty | empty |
| 8 | PAIR_HELLO | Mac name (UTF-8) | commitment (32 bytes) ‖ watch name (UTF-8) |
| 9 | PAIR_KEY | Mac ephemeral public key (65 bytes) ‖ Nm (16 bytes) | watch ephemeral public key (65 bytes) ‖ Nw (16 bytes) |
| 10 | PAIR_FINISH | empty (polled) | `[0]` pending, `[1]` confirmed (HMACed with K_mac), `[2]` rejected |

## The watch's gates (every type except PING, PUBLIC_KEYS and pairing)

1. **Authentication and replay**, as above. Every type, PING and PUBLIC_KEYS included, needs it.
2. **Gates:**
   - on a wrist (`off-body`);
   - unlocked (`keyguard-locked`);
   - not in `bedtime`, `theater` or `battery-saver` mode.

   A refusal is `ERROR "gate:<reason>[,<reason>…]"`, including `gate:paused` while Pause is on and `gate:no-screen-lock` when the watch has no secure lock.
3. **APPROVE:**
   - It refuses `gate:rssi(<rssi><-80)` below the watch's floor.
   - Otherwise it opens the approval window for 15 s and vibrates once.
4. **SIGN and ECDH:**
   - They refuse `gate:not-approved` outside the window.
   - The window closes when the link drops.

Other errors are `unknown-type:<n>` and `internal:<exception class>`. Pairing answers `pair:closed` outside its window.

## Pairing

The watch commits to its ephemeral key before it sees the Mac's. A man in the middle therefore can't grind a key to make the two codes match.

```
1. Mac → watch  PAIR_HELLO  Mac name
   watch → Mac  commit = SHA256("WU-commit" ‖ watchPub ‖ Nw) ‖ watch name (UTF-8)
2. Mac → watch  PAIR_KEY    macPub ‖ Nm
   watch → Mac  watchPub ‖ Nw          (the Mac checks it against the commitment)
   both:  T    = macPub ‖ watchPub ‖ Nm ‖ Nw
          code = BE32(SHA256("WU-code" ‖ T)[0..<4]) mod 1 000 000, shown as "123 456"
          Z    = ECDH(eph_mac, eph_watch)
          K_m2w, K_w2m, K_mac as in "Keys (from pairing)"
3. The person compares the codes and taps ✓ on the watch.
   Mac → watch  PAIR_FINISH (polled) → pending / confirmed (HMAC K_mac) / rejected
```

The Mac stores the watch name from the HELLO reply with a trailing `" (XXXX)"` Bluetooth suffix stripped, in `KeyStore.storageDirectory()`. A pairing resets both sides' rolling counters.

## Versioning

The version is byte 2 of every authenticated frame. There is no backward compatibility before 1.0: a watch refuses any other version with `auth:version`, so both sides update and pair again together. The three unauthenticated pairing frames keep version byte 2 and the v2 layout, as specified in "Frame".

| Version | Change |
|---|---|
| 4 | One key per direction (K_m2w, K_w2m) instead of one K_enc, so a reflected frame no longer decrypts. Exact sizes and a 512-byte limit, refused without throwing. Counters below 2^63. The Mac checks the reply's type. |
| 3 | AES-256-GCM on every authenticated frame, persisted rolling counters, reply-to-request binding, the watch name at pairing. |
| 2 | HMAC-SHA256 frames with an in-memory nonce cache. |

## Still planned (not in v4)

### One approval, one unlock (spike first)

The throwaway PIN becomes a one-time code:
- The APPROVE reply carries an 8-digit code, made on the watch from a secure random source.
- The agent types that code.
- The token requests PIN entry for key-1 and forwards the typed code with its SIGN.
- The watch signs only for the code of the current approval, consumes it, and then serves one ECDH in the next 5 s.

A PIN typed by hand, or one typed again later, signs nothing. This needs a lock-screen spike first. The question is whether the token receives the typed PIN through a `TKTokenPasswordAuthOperation` while macOS still unlocks the login keychain (ROADMAP P1).
