# Range

Prefix: `RANGE`. Owner docs: [UX.md §3](../UX.md), [research/spike-results.md](../research/spike-results.md) (Pass 4). Last reviewed: 2026-11-16, against the spike.

## Purpose

Range keeps the Mac from unlocking when its owner is far away. It uses the watch's Bluetooth signal strength (RSSI) as the Mac reads it. RSSI separates "in the room" from "far away or behind a wall". It can't tell 1 m from 3 m, because the body blocks more signal than distance does. Range is measured at setup without asking the person, and there is one setting for it. That is all of v0. Walking around to check the range is in the backlog (2026-11-16).

## User stories

| ID | Priority | Story |
|---|---|---|
| RANGE-S1 | P1 | As a person away from my desk, I want my Mac to refuse to unlock, so that someone at my desk can't get in. |
| RANGE-S2 | P1 | As a new user, I want range set up without a calibration step, so that setup stays short. |
| RANGE-S3 | P2 | As a person whose Mac unlocks too readily or not readily enough, I want one simple setting, so that I can change it without numbers. |
| RANGE-S4 | backlog | As a careful person, I want to walk around and see where unlocking stops, so that I trust the setting. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| RANGE-1 | WHILE the setup window is between the start of the Pair step and the end of setup, THE Mac app SHALL read the watch's RSSI once a second, and SHALL keep the readings in memory only. | `SetupPairingController.startRssiSampling` built; on-device run pending |
| RANGE-2 | WHEN setup ends, by finishing or by quitting, THE Mac app SHALL store the median of the readings as the baseline. The threshold is the baseline minus the margin, clamped to `range_threshold_dbm` (NFR.md). With fewer than 8 readings, the threshold SHALL be −70 dBm. | K2: `MacAppStateCheck` (`RssiPolicy`); on-device run pending |
| RANGE-3 | WHEN the agent asks for an approval, THE agent SHALL read the RSSI once, and a second time if the first reading is within 5 dB of the threshold. It SHALL refuse when the reading, or the average of the two, is below the threshold. | K2: `MacAppStateCheck` (`RssiPolicy`); approve walk 2026-11-16: keyboard 3/3, lap 3/3, 1 m with back turned 1/3, 3–4 m 0/3, next room 0/3 |
| RANGE-4 | THE Range setting SHALL offer Close, Room and Wide, with margins of 12, 17 and 22 dB. Room is the default, and a change SHALL apply at the next attempt. | K2: `MacAppStateCheck` (`RssiPolicy`, `RangeSetting`); `SettingsView` built; on-device run pending |
| ~~RANGE-5~~ | ~~WHILE Settings → Watch is open … "Your watch now: In range" or "Too far" …~~ Backlog (2026-11-16): v0 is the setting only. | – |
| ~~RANGE-6~~ | ~~Check range on the watch: In range or Too far once a second, a tap on each change, stopping after 2 minutes.~~ Backlog (2026-11-16). | – |
| ~~RANGE-7~~ | ~~Check range when the Mac can't be reached.~~ Backlog (2026-11-16), with RANGE-6. | – |
| RANGE-8 | THE watch SHALL refuse any approval whose reported RSSI is below −80 dBm, whatever the Mac's threshold (WATCH-3). | built (`RSSI_MIN`); untested |
| ~~RANGE-9~~ | ~~Measure Again: a 10 s reading from Settings.~~ Backlog (2026-11-16). | – |

## States and events

None in v0. Range is a stored baseline and margin, and RANGE-3 is a pure function of the reading. Check range's state machine comes with its backlog item.

## Watch states and device count

- **Ready:** RANGE-3 decides.
- **Any refusing state:** the watch refuses before RSSI matters.

With 0 paired watches, Range in Settings is disabled with "Pair a watch first".

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01…05 | n/a: Range is one control in Settings (mac-app.md) |
| CONV-MAC-06…08, -10 | applies via mac-app.md (MAC-3) |
| CONV-MAC-09 | n/a: no permission of its own; Bluetooth is asked for at Pair |
| CONV-WEAR-* | n/a: no watch screen in v0 |
| CONV-WU-01, -02 | applies: "Watch states and device count" |
| CONV-WU-03 | applies: nothing on the lock screen |
| CONV-WU-04 | applies: the watch's −80 dBm floor is not a setting (RANGE-8). Wide never goes below the −75 dBm clamp |
| CONV-WU-05 | applies: readings are logged as numbers only |
| CONV-WU-06 | applies: Range, Close · Room · Wide |
| CONV-WU-07 | n/a: no state in v0 |
| CONV-WU-08 | applies: labels describe the place ("Close to your Mac"), not dB |
| CONV-WU-09 | applies: Room is the default and can be chosen again |
| CONV-WU-10 | applies: reading RSSI costs no extra link time; it rides the approval |

## Non-goals

- Distance in metres. RSSI can't give it. No other ranging is available: the watch has no Wi-Fi RTT, Wi-Fi Aware or UWB, and the Mac has no public ranging API.
- Profiles per room or per desk.
- Self-tuning from missed unlocks (beyond-v0.md).
- In v0: Check range, the live line in Settings, Measure Again (backlog, ROADMAP "Later").
- Showing dBm anywhere in the UI.

## Open questions

None for v0.
