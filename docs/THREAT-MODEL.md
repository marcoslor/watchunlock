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
| Another process on the Mac, as the same user | Ask the agent to approve, sign or type | The agent accepts only the token extension, checked by code signature: against its own certificate in a certificate build, against the token's pinned code hash in an ad hoc build. The token checks the agent the same way, or in an ad hoc build by validating the agent inside its own app (UNLOCK-18, -19; "Ad hoc builds" below). No probe methods over XPC (UNLOCK-20). | Built (K2: XPCPolicyCheck). Needs the maintainer's on-device run, certificate and ad hoc |
| Another app on the watch | Use the keys | Keystore keys belong to the app's UID | Built (platform) |
| Someone with the Mac after a restart | Use the watch before the first login | Not possible: the agent runs only after login, so FileVault and the first login need the password | By design |

## Trust boundaries

1. **Mac ↔ watch, over BLE.** Every frame after pairing is encrypted and authenticated end to end, with one key per direction (PROTOCOL.md v4). There is no BLE bonding, and none is needed: payload encryption protects the ECDH shared secret from a passive listener. Persisted rolling counters, ±5 s timestamps and the request counter in each reply's AAD stop replay, reordering and reply substitution. A frame reflected to its sender doesn't decrypt.
2. **Token extension ↔ agent, over XPC.** The token holds no keys, and the agent holds no private keys. The agent can ask the watch to sign only inside an approval window. Each end checks the other's code signature: expected identifier, plus the same leaf certificate (certificate build) or an exact code hash (ad hoc build) (UNLOCK-18, -19).
3. **The agent ↔ the lock screen.** The agent types two keys, and only after an approval for that attempt (UNLOCK-4).

## Ad hoc builds (UNLOCK-18, -19)

The public release is signed ad hoc: no certificate, not notarized, so anyone can download and run it. An ad hoc signature has no leaf certificate to compare, so each end needs another way to name its peer. A code hash (cdhash) names one exact binary; any change to the binary or its Info.plist changes it.

**Agent checks the token (UNLOCK-18).** This is the check that matters: the agent is what asks the watch to sign. `macos/build.sh` signs the token first, reads its cdhash, writes it into the agent's Info.plist (`WatchUnlockTokenCDHash`) and only then signs the agent, so the agent's signature seals the pin. The agent requires `identifier "<token>" and cdhash H"<pin>"` of every caller. Another process as the same user can't produce a binary with that hash, so it can't reach the agent. A rebuilt or modified token has another hash and is refused until the agent is rebuilt with it. An agent with no certificate and no valid pin accepts nothing.

**Token checks the agent (UNLOCK-19).** The token is signed before the agent, so it can't embed the agent's hash (the agent's hash depends on the pin, which depends on the token). What would a fake agent gain? It would receive the data loginwindow asks the card to sign and the ephemeral public key of the key agreement. Neither is secret: the challenge is random and the public key is public. It can't forge a signature or the ECDH result, because key-1 and key-2 never leave the watch, and the watch answers only a holder of the channel keys (in the login keychain, behind the agent's access control) and only within an approval. Returning garbage makes the unlock fail, and the lock screen falls back to Touch ID and the password (UNLOCK-5). So a fake agent can cause a failed unlock (denial of service) and learn non-secret values; it can't unlock the Mac. The check is defence in depth, but it is cheap, so it stays as strong as the build allows:

- The token finds the agent in its own containing app (`…/WatchUnlock.app`, derived from the token's own bundle path; the app's executable is the agent, MAC-21), validates that bundle's static code signature with the app's identifier, and checks that the agent's sealed `WatchUnlockTokenCDHash` equals the token's own cdhash. That proves the agent on disk is the one built with this token.
- It then requires `identifier "<agent>" and cdhash H"<that agent's cdhash>"` of the XPC peer, so the process answering the Mach service must be running exactly that binary. A squatter that registered the Mach name first is refused; so is an agent swapped on disk while the old one runs.
- Rejected: an identifier-only requirement (anyone can sign ad hoc with any identifier), and a check of the peer's path through its pid (racy, and needs private API for the audit token).

What remains: an attacker who can rewrite the files inside the installed `WatchUnlock.app` can replace both binaries together. That attacker already runs code as the user and can alter the app; macOS App Management protection guards installed apps against that, and it is the same limit as a certificate build signed by a self-signed certificate whose key is in the login keychain. A certificate build keeps the leaf-certificate checks unchanged.

Other costs of ad hoc: macOS ties Bluetooth, Accessibility and the keychain item's access to the code hash, so it asks again after each update (docs/INSTALL.md).

## Fixed in review

- **Reflection (v3, fixed by v4).** One key K_enc served both directions, and a request's AAD equalled the AAD of a reply to it. A Mac request sent back to the Mac therefore decrypted as the watch's reply, and its counter was saved as the received counter, which jammed later genuine replies. It did not unlock anything: the watch never approved, so it signed nothing. v4 derives K_m2w and K_w2m, and the Mac checks the reply type (found 2026-11-17).
- **Malformed lengths (v3, fixed by v4).** The watch read the 32-bit length as a signed Int, so 0xFFFFFFFF became −1 and could make the parser throw. v4 reads lengths unsigned, demands exact sizes and caps frames at 512 bytes.

## Open questions

- **The agent's XPC callers** (UNLOCK-18, -19). Built: `build.sh` re-signs the token with the agent's certificate, or, ad hoc, pins the token's cdhash in the agent. Still unchecked, and only the maintainer can check it: a token signed by a self-signed certificate or ad hoc still loads at the lock screen, the peers accept each other in both builds, and the sandboxed token can read and validate the agent's bundle.
- **The password fallback while the card is present** (UNLOCK-5) was a lockout risk on Macs without Touch ID. The card is now present only during an approved attempt (UNLOCK-26), so the risk is limited to the few seconds of an attempt, or a card left in if the agent dies mid-attempt and isn't restarted. Still unchecked on a Mac without Touch ID.
- **The watch with no screen lock** (WATCH-4): do the keys still work? If they do, the gates rely on the off-body sensor alone.
- **One approval, one unlock.** Inside the 15 s window, any sign request reaching the watch is served. The planned one-time PIN binds an approval to one login (PROTOCOL.md, "Still planned"); it needs a lock-screen spike.
- **A relay** that forwards the radio defeats RSSI. BLE has no distance bounding; this is the stated limit (SECURITY.md).
