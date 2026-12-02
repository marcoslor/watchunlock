# WatchUnlock: UX (v0)

**The happy path is invisible.** You touch the Mac, it unlocks, and one line says which watch did it. There's nothing to learn and nothing to tune. When the watch says no, the Mac behaves exactly as if WatchUnlock weren't installed.

Scope: the Mac's lock screen only. Visual values are in [DESIGN.md](DESIGN.md), and requirements and their proofs in [specs/](specs/README.md). Ideas deliberately left out of v0 are in [design/beyond-v0.md](design/beyond-v0.md): the lock-screen pill, [Lock it], away alerts, the activity log and self-tuning range.

Decisions taken on 2026-11-16 are listed in §8.

## 1. The unlock

| Moment | Mac | Watch |
|---|---|---|
| The Mac locks (any way) | nothing changes | nothing |
| A key press, a trackpad touch or the lid opening, while locked | the lock screen as usual ("Touch ID or Password"): there is no card yet | – |
| The watch approves: 0.1–0.5 s with a live link, about 2.7 s from a dropped one | – | the unlock haptic (§4) |
| About 1 s after the touch | the card goes in for this attempt, the password field turns into a PIN field, and WatchUnlock submits it by itself | – |
| 1.7–3.0 s after the touch (live link), about 4.6 s from a dropped one | the desktop, then the toast (§2) | – |
| The watch says no, can't be reached, or is too far | nothing happens: the card never goes in, so Touch ID and the password work as usual | – |

- **Retry:** after a refusal, the next touch at least 2 s later tries again. So you put the watch on or unlock it, then press a key. Only one attempt runs at a time.
- **On the lock screen, v0 shows nothing of its own:** no overlay, and no reason when the watch refuses. "Why didn't it unlock?" is answered by the watch app's status line (§4).
- **The card is there only during an approved attempt.** While our card is registered, macOS asks for its PIN and refuses the account password, on the lock screen and in admin prompts and `sudo` alike (2026-12-01, -02). So the card is out the rest of the time: the agent adds it right before typing and removes it when the attempt ends (UNLOCK-5, -26), and the app takes it out before any admin prompt of its own (MAC-16).

## 2. The toast

- **Copy:** "Your {watch} unlocked this Mac".
  - {watch} is the name Wear OS reports, without the Bluetooth suffix: "Galaxy Watch8 Classic (A1B2)" becomes "Galaxy Watch8 Classic".
  - It can be renamed on the Mac in Settings, Watch, Name.
- **When:** once per watch unlock, about 0.3 s after the desktop appears. Never after Touch ID or a password.
- **Where:** top centre of the screen with the menu bar, just under the menu bar. It also shows over full-screen apps.
- **Look:** one glass capsule with a glyph and the sentence (DESIGN.md §1).
- **Behaviour:**
  - It fades in over 0.2 s, stays 2.5 s and fades out over 0.3 s.
  - Clicks pass through it. It never takes focus, and it never appears in Notification Center, so no notification permission is needed.
  - VoiceOver announces the same sentence once.
- **Off switch:** Settings, "Show a message after unlocking", on by default.

## 3. Range (calibration)

The least calibration we can do is none the person notices.

1. **Setup measures by itself.**
   - While the person goes through setup at the desk (about 2 minutes: pairing, the admin prompt, Accessibility), the Mac reads the watch's signal once a second.
   - **The range** is the median of those readings minus 17 dB, kept within −75 to −62 dBm. With fewer than 8 readings it's −70 dBm.
   - This works because during setup the person is at the Mac by definition, in their usual postures. It's the same rule that gave −64 dBm here (keyboard median −47).
2. **One setting:** Settings, Watch, **Range: Close · Room · Wide**. These are 12, 17 and 22 dB below the measured median. Room is the default, and a change applies at the next unlock.

That's all of v0. **In the backlog:**
- **Check range** on the watch: walk around, the watch shows In range or Too far and taps where unlocking stops.
- The same live line in Settings.
- Measure Again.

When it comes, its instructions live on the watch, because that's the device that walks with you, and the tap marks the line without looking. No speech: rooms are shared, a Mac is hard to hear from across the room, and VoiceOver users already hear the watch's screen.

**Skippable by construction:** there's no calibration step to skip. A person who skips the "Try it" step or quits setup early still gets a range: whatever was measured so far, or −70 dBm.

## 4. Watch app

A round screen and a scrolling list that follows the crown or bezel.

- **Home:** a status line, then rows.
  - Status (one at a time, most blocking first):
    - "Not paired with a Mac"
    - "Paused"
    - "Put your watch on"
    - "Unlock your watch first"
    - "Off during Bedtime mode"
    - "Off during theater mode"
    - "Off in power saving mode"
    - "Ready to unlock {Mac}"
  - Rows:
    - **Pause**, a toggle: "Paused until you turn it back on".
    - **{Mac}** with "Last unlocked 14:10" under it. Tap it for Remove.
    - **About.**
  - With no Mac paired, the rows are **Pair a Mac** and About.
- **Pairing:** "Pair with {Mac}?", the code "123 456", then ✓ and ✕. It opens from Home, Pair a Mac, and times out after 120 s. The Mac says "Open WatchUnlock on your watch and tap Pair a Mac". Wear OS limits full-screen prompts, so the watch can't pop it up by itself.
- **The unlock haptic:** the watch's feedback on each approval. It feels like a lock opening, a swell that ends in a latch click, so the wrist learns it means "a Mac is unlocking" and never mistakes it for a notification or a tap on the screen (DESIGN.md §2). The app's screens keep the system's own haptics; the app adds no other vibration.
- **Ongoing notification:** Android requires one for a background Bluetooth service. It's silent, lowest importance, says "WatchUnlock is on", and opens Home.
- **First open:** one screen, "Unlock your Mac by touching it while you wear this watch". Then the Nearby devices prompt, then the notifications prompt, each asked when it's needed, with the reason.
- **One Mac per watch.** Pairing a second Mac first asks "Replace {old Mac}?" on the watch.
- **Not in v0:** a tile, a complication, several Macs, Check range.

## 5. Mac app

One app, `WatchUnlock.app` in /Applications, with no Dock icon. It bundles the agent, the card (token extension) and the menu bar item.

**Menu bar item:** hidden by default (Settings → Show in menu bar). While it's off, Settings says "You can always open these settings by opening WatchUnlock again." The menu bar is for state you'd glance at; Settings is for things you set once. It also appears by itself while something needs attention (MAC-7), and goes away when that's fixed. Opening the app from Finder, Spotlight or Launchpad shows Settings.

```
Galaxy Watch8 Classic: Ready          (or: Not nearby · Paused · Needs attention)
✓ Unlock with Watch
──────────
Settings…                         ⌘,
Quit WatchUnlock                  ⌘Q
```

Quitting closes the menu bar item only. Unlocking keeps working, like a system feature. "Unlock with Watch" is the off switch.

**Setup window** (first launch; it resumes at the same step after a quit). It's laid out like Apple's own setup assistants, one step at a time (MAC-19):

- At the top, "Step 3 of 6" over a row of six dots ("Setup complete" on You're set).
- Then the step's symbol, its title and one line, then what the step needs.
- At the bottom, Back at the leading edge (once Pair has succeeded, **Remove Watch…** instead), and the step's one primary action at the trailing edge, as the default button.

| Step | Title · one line | Then |
|---|---|---|
| 1 | **Unlock your Mac with your watch** · "Touch your Mac while you wear your watch. Your watch approves, and your Mac unlocks." | One picture (the Mac, the watch's signal, the open lock), and two honest lines: "Anyone who touches your Mac while you're nearby, wearing your unlocked watch, can unlock it." and "After a restart, use your password once." |
| 2 | **Get the watch app** · "Install WatchUnlock on your watch from a computer." | A QR code and **Copy Download Link**, both for the project's releases page, beside four numbered steps, because a watch can't install an app from a browser download: on a computer, download the watch app from this link; turn on ADB debugging on your watch; install the app with adb, as the install guide describes; open WatchUnlock on your watch and allow Nearby devices. |
| 3 | **Pair your watch** · "Open WatchUnlock on your watch and tap Pair a Mac." | The Bluetooth prompt appears when this step starts. Then "Looking for your watch…", then the code and "Tap ✓ on your watch if it shows the same code." |
| 4 | **Link to your login** · "Approve on your watch, then enter your Mac password once to add your watch as a way to unlock." | **Link to Login**. One admin prompt follows. The card is out while it shows, so it takes the password (MAC-16). |
| 5 | **Allow typing** · "After your watch approves, WatchUnlock types a placeholder PIN on the lock screen. macOS calls this Accessibility." | **Open System Settings** goes there, and the step continues by itself once access is granted. |
| 6 | **Try it** · "Lock your Mac with ⌃⌘Q, then press any key." | It waits for the unlock. There's also a **Skip** button. |
| – | **You're set** · "Touch your locked Mac while wearing your unlocked watch to unlock it." | The Show in menu bar switch, and **Done**. |

Range is measured during steps 3 to 6 (§3).

**Settings window:** one pane, no tabs, laid out like a System Settings page. Top to bottom:

| Section | Contents |
|---|---|
| Status (no header) | the state symbol, the watch's name, the state ("Ready · Last unlocked 5 minutes ago"), and the Unlock with Watch switch. With no watch: "No watch paired" and **Set Up Watch…** |
| Needs attention | only while something in MAC-7 is true: one row per problem, each with its fix button |
| Watch | Name · Range (Close · Room · Wide), with the range's description below |
| (no header) | Show a message after unlocking · Show in menu bar, with the note above while it's off |
| Troubleshooting | Repair… · Remove Watch… · Reset WatchUnlock… |

There's no Open at login switch: once set up, the app always opens at login, because the menu bar item can only show up for Needs attention if the app is running (MAC-15).

**Two modes (MAC-22).** While setting up, the setup window is the whole app: no menu bar item, no Settings, and closing the window quits (opening WatchUnlock again resumes the step). From You're set on, the app is ready: the menu bar item appears (it can be hidden in Settings and comes back when something needs attention), opening the app shows Settings, and closing windows keeps it running. Remove Watch goes back to setting up at Pair; Reset at Welcome.

**Troubleshooting:** each action takes the card out first, so its admin prompt takes the password (MAC-16).

- **Repair…** puts back a missing `sc_auth` pairing (one admin prompt) and leaves the card out. If the watch's certificates are gone, it says to pair again.
- **Remove Watch…** removes the `sc_auth` pairing first (one admin prompt). Only then does it turn typing off and delete the session key and the certificates (MAC-17).
- **Reset WatchUnlock…** removes the `sc_auth` pairing first (one admin prompt). Only then does it remove the agent, the login item, the session key, the settings and the rest, and setup starts over at Welcome: "WatchUnlock was reset. To uninstall it, move it to the Trash, and remove WatchUnlock from your watch." (MAC-6, MAC-22)

If you cancel the admin prompt, or it fails, nothing else changes, and Settings says so: "Remove Watch cancelled. Nothing was removed."

## 6. Edge cases

| Situation | What happens |
|---|---|
| The watch is off the wrist, locked, or in bedtime, theater or power saving mode | Nothing. Touch ID and the password work as usual. The watch's status line says why. |
| The watch can't be reached (Bluetooth off, battery flat, out of range, app stopped) | Same. The menu bar shows "Not nearby". |
| Just restarted | The password once. That's FileVault and the first login; setup said so. |
| Lid closed, external keyboard | Works from the external keyboard. |
| Another user account on this Mac | Only the account that set it up. Others see the normal lock screen. |
| The watch app was removed | The menu bar shows "Needs attention". The watch never approves, so the card never goes in, and the lock screen takes the password as usual. |
| Accessibility revoked | Nothing types. The menu bar shows "Needs attention" and the menu gains "Allow Typing…". |

## 7. Copy table

One name per thing (CONV-WU-06). Code and docs use these exact strings.

| Thing | Mac | Watch |
|---|---|---|
| The app | WatchUnlock | WatchUnlock |
| The feature switch | Unlock with Watch | – |
| Pause | – | Pause / Paused |
| The toast | Your {watch} unlocked this Mac | – |
| Pairing | Pair · "Tap ✓ on your watch if it shows the same code." | Pair a Mac · Pair with {Mac}? |
| Pairing declined | Pairing was declined on your watch. | – |
| Pairing timed out | Nobody confirmed in time. Try again. | – |
| Range | Range: Close · Room · Wide | – |
| States | Ready · Not nearby · Paused · Needs attention | the status lines in §4 |
| Remove | Remove Watch… | Remove |

## 8. Decisions (2026-11-16)

- **Watch feedback:** haptics only, a memorable pattern of its own. No notification.
- **Range:** measured silently at setup, plus the Close · Room · Wide setting. Check range is in the backlog.
- **Macs:** one per watch. A new pairing asks "Replace {old Mac}?".
- **Menu bar item:** hidden by default. It shows up by itself while something needs attention.
- **Still open:** the app's name and icon, and the exact haptic, to be picked from candidates felt on the watch (DESIGN.md §2).
