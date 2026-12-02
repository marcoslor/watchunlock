# Pairing and the login link

Prefix: `PAIR`. Owner docs: [UX.md §4–5](../UX.md), [PROTOCOL.md "Pairing"](../PROTOCOL.md). Last reviewed: 2026-11-16, against the spike.

## Purpose

Pairing makes the shared session key that authenticates every request between one Mac and one watch. A person confirms it by comparing a 6-digit code on both screens. The login link then registers the card, whose keys are on the watch, and adds it to the person's macOS login with `sc_auth pair`.

## User stories

| ID | Priority | Story |
|---|---|---|
| PAIR-S1 | P1 | As a new user, I want to pair my watch and Mac by comparing one code, so that I know I paired the right devices. |
| PAIR-S2 | P1 | As a new user, I want one admin password prompt to link the watch to my login, so that setup is short and I know what changed. |
| PAIR-S3 | P2 | As a person replacing a watch or a Mac, I want to remove a pairing on either side and pair again. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| PAIR-1 | WHEN the Pair step starts, THE Mac app SHALL ask for Bluetooth access if it has none. IF access is denied, THEN the step SHALL show "WatchUnlock needs Bluetooth to talk to your watch" and **Open System Settings**. | K2: `MacAppStateCheck` (`MacPairingMachine`); `SetupPairingController` built; on-device run pending |
| PAIR-2 | WHEN the Mac finds a watch that shows Pair a Mac, THE Mac app SHALL show the code as two groups of three monospaced digits, with the line "Tap ✓ on your watch if it shows the same code." | K2: `MacAppStateCheck` (`MacPairingMachine`); `SetupWindowView` built; on-device run pending |
| PAIR-3 | WHEN a Mac starts pairing WHILE the watch shows Pair a Mac, THE watch SHALL show "Pair with {Mac}?", the same code, and ✓ and ✕. It SHALL give up after 120 s. | user test 2026-11-16 (code matched); K1: `PairingMachineTest` (120 s timeout added in `PairingState`) |
| PAIR-4 | THE code SHALL come from both devices' ephemeral keys and nonces, after the watch committed to its key (PROTOCOL.md). It is displayed, never typed. | K1 `ProtocolTest` (cross-language vectors) |
| PAIR-5 | WHEN the person taps ✓, THE Mac SHALL store the two channel keys K_m2w and K_w2m (AES-256-GCM, PROTOCOL.md v4) in the login Keychain and show "Paired". THE watch SHALL store them in Android Keystore, K_m2w decrypt-only and K_w2m encrypt-only. The PAIR_HELLO reply also carries the watch's name, which the Mac stores. | K1 and Swift `ProtocolCheck` vectors (v4); K2: `MacAppStateCheck` (`WatchName`); on-device re-pair pending |
| PAIR-6 | IF the person taps ✕, THEN THE Mac SHALL show "Pairing was declined on your watch." with **Try Again**. IF 120 s pass, THEN it SHALL show "Nobody confirmed in time. Try again." | K2: `MacAppStateCheck` (`MacPairingMachine`); `SetupWindowView` built; on-device run pending |
| PAIR-7 | IF a Mac is already paired WHEN another Mac starts pairing, THEN THE watch SHALL show "Replace {old Mac}?" before the code. ✓ continues pairing and, on success, removes the old Mac's keys and session key. ✕ ends pairing and keeps the old Mac. One Mac per watch in v0 (2026-11-16). | K1: `PairingMachineTest`; `PairingState` + `MainActivity` built; on-device run pending |
| PAIR-8 | WHEN a pairing is removed on one side, THE other side SHALL show "Pair again" at its next contact, from the watch's `auth:not-paired` or `auth:decrypt` reply. | untested |
| PAIR-9 | WHEN the Link to your login step runs, THE Mac SHALL get one approval from the watch, which taps once, and save the watch's certificates. It SHALL then run `sc_auth pair` for the login key hash through one admin prompt, with the card out while the prompt shows; the admin shell adds the card for the pair and removes it after (MAC-16, UNLOCK-26). | maintainer run 2026-11-16 (by hand, card added before the prompt); K2: `MacAppStateCheck` (`LoginLinkMachine`, the admin pair command); `SystemBridge.prepareCertificatesWithWatchApproval` + `SetupWindowView` built; run with the card out pending |
| PAIR-10 | IF the person cancels the admin prompt, THEN the step SHALL say "WatchUnlock can't unlock your Mac without this step." and offer **Try Again**. The card SHALL stay out, and the saved login key hash SHALL be cleared. | K2: `MacAppStateCheck` (`LoginLinkMachine`); `WatchUnlockModel.runLoginLinkStep` built (`SystemBridge.removeCard()` on cancel); on-device run pending |
| PAIR-11 | THE pairing hash given to `sc_auth pair` SHALL be the SHA-1 of the login key's public key, as `sc_auth identities` lists it, not the certificate's SHA-1. | maintainer run 2026-11-16; the agent's `prepareCardCerts` uses `sha1Hex(keys.key1)`; `SystemBridge.loginKeyHash` derives the same from the saved certificate |
| PAIR-12 | THE watch SHALL answer only the three pairing messages without authentication (PROTOCOL.md). | `--auth-test` 2026-11-16 |
| PAIR-13 | WHEN Remove Watch or Reset removes the pairing, THE Pair step SHALL start over: it SHALL forget its last result and look for the watch again, never show "Paired with …" without a stored pairing. (2026-12-02: after Uninstall, setup showed "Paired with …" and offered no way on.) | K2: `MacAppStateCheck` (`MacPairingMachine` reset); `SetupPairingController.cancelPairing` built |
| PAIR-14 | WHILE the Pair step is open, THE Mac SHALL keep looking for the watch with no deadline: no watch in range, a failed connection, or `pair:closed` (the watch isn't showing Pair a Mac yet) SHALL mean "keep looking", with a 3 s pause between connections. Only a reply that shows the two apps can't pair (another protocol version, a garbled frame), ✕, or leaving the step SHALL end the search. (2026-12-02: the Mac reached the watch before Pair a Mac was open, got `pair:closed` and showed "Could not connect".) | K2: `MacAppStateCheck` (`PairingSearch`); `SetupPairingController.launchBlePairing` built; on-device run pending |
| PAIR-15 | WHEN Link to Login starts, THE Mac SHALL say it is looking for the watch until the agent has connected to it and sent the approval request, and only then ask the person to approve on their watch; the wait for approval SHALL start when the request reaches the watch. (2026-12-02: the window said "Waiting for you to approve on your watch…" while the agent could not find the watch, so nothing ever reached it.) | K2: `MacAppStateCheck` (`LoginLinkMachine` reachingWatch → approvingOnWatch); agent `card-prep-phase.txt`; on-device run pending |

## States and events

Pairing on the watch. States: **Idle**; **Committed** (HELLO answered); **Revealed** (KEY answered; the code is shown); **Confirmed**; **Rejected**.

| State \ Event | PAIR_HELLO | PAIR_KEY | ✓ | ✕ | PAIR_FINISH poll | 120 s |
|---|---|---|---|---|---|---|
| Idle | → Committed: commit | refuse | ignored | ignored | answer "pending" | ignored |
| Committed | → Committed: new commit | → Revealed: reveal, show code | ignored | ignored | answer "pending" | → Idle |
| Revealed | → Committed: restart | refuse | → Confirmed: store key | → Rejected | answer "pending" | → Idle |
| Confirmed | → Committed: a new pairing (PAIR-7) | refuse | ignored | ignored | answer "confirmed", MACed | ignored |
| Rejected | → Committed | refuse | ignored | ignored | answer "rejected" | → Idle |

## Watch states and device count

- **Pairing:** works with the watch off the wrist, because it isn't an approval. The watch must be unlocked to tap ✓, which is the system's own rule.
- **The login link (PAIR-9):** needs the watch ready (on the wrist, unlocked).

With 0 paired: Pair a Mac. With 1: PAIR-7.

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01…02 | applies via the setup window (MAC-4) |
| CONV-MAC-03 | n/a |
| CONV-MAC-04 | applies: one setup window (MAC-4) |
| CONV-MAC-05 | n/a |
| CONV-MAC-06…08, -10 | applies via mac-app.md |
| CONV-MAC-09 | applies: PAIR-1 (Bluetooth), PAIR-9 (admin prompt) |
| CONV-WEAR-01…05 | applies via watch-app.md (WATCH-9) |
| CONV-WEAR-06 | applies: Nearby devices is asked for on first open (WATCH-10) |
| CONV-WEAR-07 | applies: the pairing screen gives up after 120 s |
| CONV-WEAR-08 | applies |
| CONV-WU-01 | applies: PAIR-7 |
| CONV-WU-02 | applies: "Watch states and device count" |
| CONV-WU-03 | n/a |
| CONV-WU-04 | applies: pairing creates no way around a gate |
| CONV-WU-05 | applies: the code, the keys and the nonces are never logged |
| CONV-WU-06 | applies: Pair, Pair a Mac, Pair with {Mac}?, Pair again |
| CONV-WU-07 | applies: the table above |
| CONV-WU-08 | applies: PAIR-6, PAIR-10 say what to do |
| CONV-WU-09 | applies: Remove on both sides (PAIR-8), Reset (MAC-6) |
| CONV-WU-10 | n/a |

## Non-goals

- Pairing through a phone, a QR code or an account.
- Several Macs per watch (backlog; decided 2026-11-16).

## Open questions

None for v0.
