# Threat model

WatchUnlock is pre-release. This page states what the design promises and what it doesn't, citing the docs and the code. Where something is not yet decided or not yet checked, it is listed under "Open questions" rather than guessed. To report a problem, see [SECURITY.md](../SECURITY.md).

Sources: [ARCHITECTURE](ARCHITECTURE.md), [PROTOCOL](PROTOCOL.md), [AGENTS](../AGENTS.md), [spike results](research/spike-results.md).

## Assets

| Asset | Where it lives | Source |
|---|---|---|
| The card's private keys (key-1 login, key-2 wrap) | Android Keystore on the watch, made there, not exportable, `setUnlockedDeviceRequired(true)` | ARCHITECTURE "The watch side"; `Keys.kt` |
| The channel keys (K_m2w, K_w2m) | The Mac's login Keychain (and the agent's memory); the watch's Keystore, one single-purpose key per direction | ARCHITECTURE "Stored on the Mac"; `SessionKey.kt` |
| The login link | One `sc_auth` pairing of key-1 to the user | ARCHITECTURE |
| The Mac's lock screen | macOS; WatchUnlock types only a throwaway PIN | AGENTS "Nothing types unless the watch said yes" |

## Who might attack, and what stops them

| Attacker | Goal | What stops them | Status |
|---|---|---|---|
| Someone at the Mac while the owner is away | Unlock it by touching it | RSSI below the range threshold: the Mac doesn't ask. Watch floor −80 dBm. | Built. Walk test: 0/3 at 3–4 m and 0/3 in the next room |
| Someone at the Mac while the owner is nearby, wearing their unlocked watch | Unlock it by touching it | Nothing. This is the feature, as with Apple Watch Auto Unlock. The watch taps on each approval (UNLOCK-15). | Accepted, and stated in setup |
| Someone at the Mac who types a PIN by hand | Unlock without the agent | The watch signs only within 15 s of an approval, so the token can't sign. Still planned: a one-time code per approval (PROTOCOL.md, "Still planned"), so a typed PIN signs nothing even inside the window | Built (window). 5/5 sign and 5/5 ECDH refused |
| Someone with the owner's watch, off the wrist | Unlock the Mac | Off-body gate; the keyguard locks when the watch comes off the wrist | Built. User test |
| A relay attacker (two radios forwarding BLE) | Make a far watch look near | Nothing beyond RSSI, which a relay defeats. The watch must still be on a wrist and unlocked. | Accepted as a known limit (SECURITY.md) |
| A BLE attacker in range | Forge, replay, reorder, reflect or tamper with frames | AES-256-GCM with one key per direction, ±5 s timestamps and persisted rolling counters; a reply's AAD names its request, and its type must match (PROTOCOL.md v4) | Built. Cross-language vectors and rejection tests on both sides, with a v3 control proving the reflection test bites; `--auth-test` on-device (maintainer only) |
| A BLE attacker in range | Crash or wedge the watch app with malformed frames | Exact sizes, a 512-byte limit and unsigned lengths, refused before decryption; no exception escapes the GATT handler (PROTOCOL.md v4, "Sizes") | Built. Truncation, extension, every-bit-flip and length-field tests on both sides |
| A passive BLE listener near an unlock | Capture key-2's shared secret | Every authenticated payload, including the ECDH reply, is encrypted with AES-256-GCM | Built (since protocol v3) |
| A man in the middle at pairing | Pair their own key | The watch's commitment, and the 6-digit code compared by a person | Built (PAIR-4) |
| Another process on the Mac, as the same user | Ask the agent to approve, sign or type | The agent accepts only the token extension, checked by code signature against its own certificate, and the token checks the agent the same way (UNLOCK-18, -19). No probe methods over XPC (UNLOCK-20). | Built (K2: XPCPolicyCheck). Needs the maintainer's signed build on the Mac |
| Another app on the watch | Use the keys | Keystore keys belong to the app's UID | Built (platform) |
| Someone with the Mac after a restart | Use the watch before the first login | Not possible: the agent runs only after login, so FileVault and the first login need the password | By design |

## Trust boundaries

1. **Mac ↔ watch, over BLE.** Every frame after pairing is encrypted and authenticated end to end, with one key per direction (PROTOCOL.md v4). There is no BLE bonding, and none is needed: payload encryption protects the ECDH shared secret from a passive listener. Persisted rolling counters, ±5 s timestamps and the request counter in each reply's AAD stop replay, reordering and reply substitution. A frame reflected to its sender doesn't decrypt.
2. **Token extension ↔ agent, over XPC.** The token holds no keys, and the agent holds no private keys. The agent can ask the watch to sign only inside an approval window. Each end checks the other's code signature: same leaf certificate, expected identifier (UNLOCK-18, -19).
3. **The agent ↔ the lock screen.** The agent types two keys, and only after an approval for that attempt (UNLOCK-4).

## Fixed in review

- **Reflection (v3, fixed by v4).** One key K_enc served both directions, and a request's AAD equalled the AAD of a reply to it. A Mac request sent back to the Mac therefore decrypted as the watch's reply, and its counter was saved as the received counter, which jammed later genuine replies. It did not unlock anything: the watch never approved, so it signed nothing. v4 derives K_m2w and K_w2m, and the Mac checks the reply type (found 2026-11-17).
- **Malformed lengths (v3, fixed by v4).** The watch read the 32-bit length as a signed Int, so 0xFFFFFFFF became −1 and could make the parser throw. v4 reads lengths unsigned, demands exact sizes and caps frames at 512 bytes.

## Open questions

- **The agent's XPC callers** (UNLOCK-18, -19). Built: `build.sh` now re-signs the token with the agent's certificate. Still unchecked, and only the maintainer can check it: a token signed by a self-signed certificate still loads at the lock screen, and the signed peers accept each other.
- **The password fallback while the card is present** (UNLOCK-5) was a lockout risk on Macs without Touch ID. The card is now present only during an approved attempt (UNLOCK-26), so the risk is limited to the few seconds of an attempt, or a card left in if the agent dies mid-attempt and isn't restarted. Still unchecked on a Mac without Touch ID.
- **The watch with no screen lock** (WATCH-4): do the keys still work? If they do, the gates rely on the off-body sensor alone.
- **One approval, one unlock.** Inside the 15 s window, any sign request reaching the watch is served. The planned one-time PIN binds an approval to one login (PROTOCOL.md, "Still planned"); it needs a lock-screen spike.
- **A relay** that forwards the radio defeats RSSI. BLE has no distance bounding; this is the stated limit (SECURITY.md).
