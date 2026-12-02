# Watch app

Prefix: `WATCH`. Owner docs: [UX.md §4](../UX.md), [DESIGN.md §2](../DESIGN.md), [PROTOCOL.md](../PROTOCOL.md). Last reviewed: 2026-11-16, against the spike (`watch-app/`). 2026-12-02: the screens moved to Wear Compose Material 3.

## Purpose

The watch holds the card's keys and decides every unlock. Its screens tell the person whether it is ready, and why not. They also pause it, pair a Mac and check range. The rest of the time it runs unseen as a Bluetooth service.

## User stories

| ID | Priority | Story |
|---|---|---|
| WATCH-S1 | P1 | As a person whose Mac didn't unlock, I want my watch to say why in one line, so that I know what to fix. |
| WATCH-S2 | P1 | As a person, I want the watch to refuse whenever it's off my wrist, locked, or in bedtime mode, without my setting anything. |
| WATCH-S3 | P2 | As a person lending my Mac or in a meeting, I want to pause unlocking from my watch. |
| WATCH-S4 | P2 | As a person, I want the app to cost little battery. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| WATCH-1 | THE Home screen SHALL show one status line: the first that applies of "Not paired with a Mac", "Paused", "Put your watch on", "Unlock your watch first", "Off during Bedtime mode", "Off during theater mode", "Off in power saving mode", "Ready to unlock {Mac}". It SHALL update within 1 s of the change. | K1: `WatchStatusTest`; `MainActivity` built; on-device run pending |
| WATCH-2 | WHILE Pause is on, THE watch SHALL refuse every approval with `gate:paused` and stop advertising. WHEN Pause is turned off, it SHALL resume both. | K1: `ApprovalWindowMachineTest` + `WatchStatusTest`; `Gates` + `WatchUnlockService` + `MainActivity` built; on-device run pending |
| WATCH-3 | THE watch SHALL approve only while on a wrist (off-body sensor), unlocked, and not in bedtime, theater or battery-saver mode, with a reported RSSI of at least −80 dBm. It SHALL sign or agree a key only within 15 s of an approval, and SHALL clear that window when the link drops. No setting changes any of this (CONV-WU-04). | K1: `ApprovalWindowMachineTest`; `--approve-test` and lock-screen runs 2026-11-16; on-wrist and off-wrist user tests |
| WATCH-4 | IF the watch has no secure screen lock, THEN Home SHALL show "Set a screen lock to use WatchUnlock" and the watch SHALL refuse every approval. | K1: `WatchStatusTest`; `Gates.hasScreenLock` + `MainActivity` built; on-device check pending |
| WATCH-5 | WHEN the watch approves, it SHALL play the unlock haptic (DESIGN.md §2). The unlock haptic SHALL feel like a lock opening (a latch), the same every time, and unlike any system or UI haptic. The app's screens keep the platform's own haptics (Wear OS Material 3 defaults); the app adds no other vibration of its own (UNLOCK-15). | K1: `UnlockHapticTest` (default is the latch, B); `UnlockHaptic` + `WatchUnlockService` built; on-device feel check pending |
| WATCH-6 | WHILE the service runs, THE watch SHALL show its ongoing notification on a silent, lowest-importance channel, titled "WatchUnlock is on". Tapping it SHALL open Home. | `WatchUnlockService.startForegroundCompat` (`IMPORTANCE_MIN`, `"WatchUnlock is on"`) built; on-device check pending |
| WATCH-7 | WHILE no Mac is connected and an approval could succeed, THE watch SHALL advertise. WHILE one couldn't (any WATCH-3 gate, or Pause), it SHALL not advertise. It SHALL change within 1 s of a gate changing. | spike Pass 4; `WatchUnlockService.updateAdvertising` + `Gates` observers built |
| WATCH-8 | WHEN the watch restarts or the app is updated, THE service SHALL start again without the app being opened. | `BootReceiver` + `AndroidManifest.xml` (`BOOT_COMPLETED`, `MY_PACKAGE_REPLACED`) built; on-device reboot check pending |
| WATCH-9 | THE app's screens SHALL be round-safe scrolling lists that follow the bezel or crown, with swipe right to go back (CONV-WEAR-01…04). Swipe right goes where Back goes, except on the pairing ✓ / ✕ prompts, which need a tap. Scrolling SHALL keep up with the display in the shipped (R8-optimised release) build, and the 1 s screen refresh SHALL make no Keystore or PackageManager call (2026-12-02: the debug build with a Keystore read every second rendered at a very low frame rate). | K1: `WatchUiModelTest`, `CachedValueTest`; release build `isMinifyEnabled`; frame rate on device pending; Wear Compose Material 3 (`WatchScreens.kt`) on the watch 2026-12-02 |
| WATCH-10 | WHEN the app is opened for the first time, THE app SHALL show one screen saying what it does, and then ask for Nearby devices and notifications, each with its reason. IF Nearby devices is denied, THEN Home SHALL show "WatchUnlock needs Nearby devices to talk to your Mac" and **Allow**. | K1: `WatchStatusTest`; `MainActivity` onboarding + permission checks built; on-device run pending |
| WATCH-11 | THE {Mac} row SHALL show "Last unlocked {time}", using the watch's time format. Tapping the row SHALL offer Remove, and a confirm: "Remove {Mac}? It won't unlock with this watch." | `SessionKey.recordUnlocked` + `MainActivity` (`MAC_DETAIL`, `CONFIRM_REMOVE`) built; on-device run pending |
| WATCH-12 | THE watch SHALL log each request as its type, the gate decision, reason codes and durations, never a name or key material (CONV-WU-05). | `scripts/check-rules.sh` R-PRIV-1 and R-KEY-2 pass |
| WATCH-13 | WHEN the watch approves, THE watch SHALL keep its CPU awake until the approval window ends, and SHALL let it sleep as soon as the window closes (15 s, link drop or Pause). (2026-12-02: every SIGN or ECDH the watch never answered came while it was in ambient mode; every one served came with the screen on.) | K1: `ApprovalWindowMachineTest`; lock-screen runs with the watch in ambient mode pending |

## States and events

The gates (`Gates.kt`) are inputs, not a mode. The approval window is a state machine: **Closed**, then **Open(until)**.

| State \ Event | APPROVE allowed | APPROVE refused | SIGN / ECDH | 15 s elapse | link drops | Pause on |
|---|---|---|---|---|---|---|
| Closed | → Open(now + 15 s): vibrate, keep awake | stay: reply with the reason | refuse `gate:not-approved` | ignored | ignored | stay |
| Open | → Open(now + 15 s): vibrate, keep awake | stay: reply with the reason | serve, if the gates still allow; after 15 s → Closed: sleep, refuse | → Closed: sleep | → Closed: sleep | → Closed: sleep |

## Watch states and device count

The status line (WATCH-1) covers every state in CONV-WU-02. "Out of range" and "unreachable" are the Mac's view. The watch shows "Ready" in those states, because it can't know.

With 0 Macs, Home shows Pair a Mac and About. With 1 Mac, see UX.md §4.

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-* | n/a: watch only |
| CONV-WEAR-01…04 | applies: WATCH-9 |
| CONV-WEAR-05 | applies: WATCH-5; the unlock haptic is the app's only vibration of its own, and the UI keeps the platform's haptics |
| CONV-WEAR-06 | applies: WATCH-10 |
| CONV-WEAR-07 | applies: WATCH-7 |
| CONV-WEAR-08 | applies: no phone app |
| CONV-WU-01 | applies: "Watch states and device count" |
| CONV-WU-02 | applies: WATCH-1 |
| CONV-WU-03 | n/a |
| CONV-WU-04 | applies: WATCH-3, WATCH-4 |
| CONV-WU-05 | applies: WATCH-12 |
| CONV-WU-06 | applies: UX.md §7 |
| CONV-WU-07 | applies: the table above |
| CONV-WU-08 | applies: the status lines say what to do |
| CONV-WU-09 | applies: Pause and resume on the same row; Remove under the Mac row |
| CONV-WU-10 | applies: WATCH-7; battery numbers in NFR.md |

## Non-goals

- A phone app.
- A tile and a complication (beyond-v0.md).
- A setting for any gate.
- Pause with a timer (beyond-v0.md: 1 hour, until tomorrow).
- Several Macs (one per watch in v0, PAIR-7) and Check range (range.md backlog).

## Open questions

- WATCH-5: the default is B, the latch (2026-12-02: "the unlocking one MUST be distinct and translate to an unlocking mechanism"). Feel it on the watch to confirm.
- [NEEDS CLARIFICATION] WATCH-4: do `setUnlockedDeviceRequired` keys already refuse on a watch with no screen lock? That needs a check on the watch, and the answer decides whether WATCH-4 is a UI rule or also a key rule.
