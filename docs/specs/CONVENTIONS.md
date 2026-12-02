# Conventions baseline

Every surface spec in `docs/specs/` answers each line below with one of four answers:
- **applies**, with the requirement ID that carries it;
- **n/a**, with a reason;
- **deviates**, with a reason the person approved;
- `[NEEDS CLARIFICATION]`.

A line the product claims is proved by a check that names the ID. These are the things a Mac, Wear OS or security-minded user expects without being told, so no feature request will mention them.

## macOS

| ID | Convention |
|---|---|
| CONV-MAC-01 | **⌘,** opens Settings. **⌘W** closes the key window. **⌘Q** quits the app. None of these is taken for anything else. |
| CONV-MAC-02 | **Esc** closes the frontmost sheet or menu without acting. **Return** triggers the default button. **Tab** / **⇧Tab** move focus through every control, with Full Keyboard Access on. |
| CONV-MAC-03 | Clicking the menu bar item opens its menu, and clicking again or pressing Esc closes it. The item can be hidden, and opening the app from Finder or Spotlight then shows Settings. |
| CONV-MAC-04 | A window that represents one thing exists **once**: Settings and Setup. Opening it again brings the existing one to the front. Windows never open off-screen. |
| CONV-MAC-05 | Once set up, closing the last window does not quit the app. The unlock keeps working without any window open. While setting up, the setup window is the app, so closing it quits (MAC-22). |
| CONV-MAC-06 | Light and Dark appearance, an accent colour, and Increase Contrast all render legibly. |
| CONV-MAC-07 | Every control has a VoiceOver label and role. Transient messages are announced once. Focus order follows reading order. |
| CONV-MAC-08 | Reduce Motion replaces non-essential animation with opacity. Reduce Transparency replaces glass with a solid fill. Text follows the system size where SwiftUI allows. Nothing is conveyed by colour alone. |
| CONV-MAC-09 | A permission (Bluetooth, Accessibility, admin password) is asked for only in the step that needs it, and the step says why first. A denied permission disables only its feature, and the app says what to do. |
| CONV-MAC-10 | Every clickable custom control has a hover and a pressed state. A disabled control is dimmed neutral, never accent-tinted. |

## Wear OS

| ID | Convention |
|---|---|
| CONV-WEAR-01 | **Round screens:** content stays inside the round-safe inset. Lists scroll with the rotating bezel or crown, and the top and bottom items scale down at the edges as system lists do. |
| CONV-WEAR-02 | **Swipe right dismisses** a screen and returns to the previous one. Nothing else takes that gesture. |
| CONV-WEAR-03 | Text follows the system font size. Every tappable target is at least 48 dp. Screens follow the system theme. |
| CONV-WEAR-04 | **Ambient and timeout:** an open screen dims or returns to the watch face as the system does. Nothing burns in, and nothing keeps the screen on. |
| CONV-WEAR-05 | **Haptics** use the system's vibration intensity. A tap means one thing everywhere in the app. |
| CONV-WEAR-06 | Runtime permissions (Nearby devices, notifications) are asked for in context, with a reason. A denied permission says what stops working and how to fix it. |
| CONV-WEAR-07 | **Battery:** no wakeups, scans or advertising while nothing can succeed. A notification the app posts is silent unless it asks the person to act. |
| CONV-WEAR-08 | The app works with the phone away, and it needs no phone app. |

## WatchUnlock's own

| ID | Convention |
|---|---|
| CONV-WU-01 | **Device count.** Each surface says what it shows with **0 and 1** paired devices, and with 2+ once several Macs are supported. |
| CONV-WU-02 | **Watch states.** Each surface says what it shows for every one of these: ready; off the wrist; locked; bedtime, theater or battery saver; paused; out of range; unreachable; not paired. |
| CONV-WU-03 | **The lock screen is the system's.** In v0, WatchUnlock draws nothing on the lock screen, and a refusal leaves the lock screen exactly as macOS shows it. Reasons are shown on the watch. |
| CONV-WU-04 | **Gates are not settings.** No setting, debug flag or hidden default turns off an on-wrist, unlocked, bedtime, theater or battery-saver gate, the approval window, or the range floor. |
| CONV-WU-05 | **Privacy.** No key material, nonces, MACs, the PIN, or people's, Macs' or watches' names in logs or crash reports. A name appears only on screen. |
| CONV-WU-06 | **Names.** One name per thing across the Mac, the watch and the docs: the copy table in docs/UX.md §7. |
| CONV-WU-07 | **Stateful behaviour** is one explicit state machine (AGENTS.md), and its state/event table is in the surface spec. |
| CONV-WU-08 | **Labels say what happens.** An action's name states its result in plain words ("Remove Watch…", not "Reset"). An error says what to do next, never an internal code. |
| CONV-WU-09 | **Every way in has a way out:** pause and resume, pair and remove, set up and reset. Each way out is visible where the way in was. |
| CONV-WU-10 | **Performance and battery** meet docs/NFR.md. A change that moves a number records the before and after. |
