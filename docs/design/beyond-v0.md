# WatchUnlock: product UX plan (lock screen only)

> **Beyond v0.** The full product plan written before the v0 cut on 2026-11-16. v0 is [../UX.md](../UX.md). It replaced this page's lock-screen pill, watch notifications, [Lock it] and away alerts with one toast after unlocking. Keep this page as the menu for later versions; when an item is picked up, it moves into a spec.

Scope: unlocking the Mac's lock screen with a Wear OS watch. No admin prompts, no sudo. Distributed without notarization.

Facts this plan builds on (all measured, see [../research/spike-results.md](../research/spike-results.md)):
- The unlock takes 1.7–3 s with a live link, about 4.6 s from a dropped link.
- Distance: "same room" via RSSI, per-pair threshold.
- A lock-screen overlay works through private SkyLight (level ≥ 400, 60 fps).
- The watch gates on: on wrist, unlocked, not bedtime / theater / battery saver.
- The watch only signs within 15 s of an approval.

---

## 1. Showing that the watch unlocked the Mac

The goal is the same moment Apple has: you touch the Mac, see that the watch is handling it, then feel the watch confirm. Every refusal says *why*, so the user never stares at a "PIN" field wondering.

### Mac lock screen: overlay pill above the avatar
| Moment | Pill shows | Timing |
|---|---|---|
| Key press, lid open or trackpad touch while locked | ◌ spinner · "Looking for Galaxy Watch…" | under 100 ms after input, covering the reconnect time |
| Watch approved | ⌚ "Unlocking with Galaxy Watch" (spinner turns into a check mark) | about 0.3–2.5 s |
| Unlocked | the pill fades with the lock screen | |
| Refused | a reason for 3 s, then fade, leaving password / Touch ID as normal | |

Refusal messages are short and say what to do:
- "Watch is off your wrist"
- "Unlock your watch first"
- "Move closer to your Mac" (RSSI)
- "Watch not found. Is Bluetooth on?"
- "Turn off Bedtime mode on your watch"
- "Mac Unlock is paused" (paused from the watch or the menu bar)

Privacy: anyone at the Mac can read these. A setting "Show reasons on lock screen" (default on) switches to a generic "Use Touch ID or password".

The FakePIN field: the helper types `x`⏎ about 1 s after the press, so the field flashes one dot. Accepted for v1. The pill draws attention away from it.

### Watch
- **Approval:** one short haptic tick (it means "your Mac asked").
- **Unlocked:** a distinct double tick, plus the notification "Unlocked MacBook Air · 14:10" with the action **[Lock it]**. The Mac sends a new `UNLOCKED` message, so the confirmation only appears once the Mac really reaches the desktop, unlike today's "Unlocking…" at approval time.
  - **[Lock it]** ("that wasn't me") needs the link to stay up for about 30 s after unlock. The cost is about 30 s of connection per unlock, which is small. The Mac locks immediately when the watch sends `LOCK`.
- **Away alert** (Apple doesn't have this): the watch is on your wrist and unlocked, but RSSI is too far, and someone touched the Mac. You get "Someone tried to unlock MacBook Air" with an [OK] action. Rate-limited to one per 5 min.

### Mac desktop (after unlock)
- An optional HUD toast "Unlocked by Galaxy Watch" for 1.5 s at the top. Off by default, since Apple shows nothing.
- **Activity log** (menu bar → Recent activity): every unlock and every refusal, with time, reason and RSSI. This is the security audit trail.

---

## 2. Calibration

The user never sees "dBm". They see **range**.

**During setup (about 30 s):**
1. "Sit at your Mac the way you usually do, hands on the keyboard." A 10 s capture with a live signal meter that fills as samples arrive. Done when 8 or more samples are in.
2. *(optional, recommended)* "Now stand where unlocking should **stop**, for example your doorway." A 6 s capture.
3. The result screen shows the range on a simple bar from "Your desk" to "Stops here". Without step 2, the threshold is the keyboard median − 17 dB. With step 2, it's the midpoint between the near p10 and the far p90, clamped to [−75, −62]. If near and far overlap: "These spots are too close together to tell apart. We'll unlock anywhere in this room."

**In Settings → Range:**
- A slider: **Close · Room · Wide**, which maps to a margin of −12 / −17 / −22 dB from the keyboard baseline.
- **Live check:** "Your watch right now: ▮▮▮▯ · Would unlock: Yes", updating once per second while the pane is open. This is the main tuning tool: walk around with the pane open.
- **Recalibrate** re-runs the setup steps. It's suggested after re-pairing, a new watch or a new Mac.

**Self-tuning (silent):**
- **Drift:** keep the RSSI from successful unlocks and slowly track the keyboard baseline (an exponentially weighted average, at most 1 dB per week).
- **Misses:** if a refusal for being "too far" is followed within 10 s by a password or Touch ID unlock, count it as a miss. After 3 misses in a week, a menu-bar suggestion: "Your watch was often just out of range. Widen the range?" with [Widen] [Keep].

---

## 3. Watch app (Wear OS)

The watch app is standalone. No phone companion app is needed.

**Main screen** (scrolling list):
- **Status hero:** a large icon and one line.
  - "Ready · MacBook Air"
  - "Paused for 52 min"
  - "Unlock your watch to use Mac Unlock"
  - "Bedtime mode: unlock is off"
- **Paused toggle:** pause for 1 h, until tomorrow, or indefinitely.
- **Paired Macs:** each row shows its name and when it was last used. Tapping one gives *Rename*, *Test vibration* and *Remove*.
- **Pair new Mac.**
- **Settings:** haptics, unlocked notifications, away alerts, and "About & privacy".

**Pairing screen:** "Pair with *MacBook Air*?", a big code "123 456", and [✓] [✕]. It times out after 120 s.

**Tile** (swipe from the watch face): the status, plus one button that toggles pause. This is the primary everyday surface. **Complication** (optional): a small lock glyph, filled when ready and outlined when paused.

**Notifications:**
- **Unlocked**, with [Lock it]: high importance, auto-dismissed after 60 s.
- **Away alert.**
- **Pairing request:** shown when the Mac starts pairing while the app isn't open. It opens the pairing screen.
- **The required ongoing service notification:** a MIN-importance silent channel, titled "Mac Unlock".

**Onboarding (first launch, 3 screens):**
1. What it does, and that it only works while the watch is on your wrist and unlocked.
2. Permissions:
   - Nearby devices (Bluetooth).
   - Notifications.
   - Battery optimization exemption, requested only if the soak test shows Wear OS kills the service.
3. "Now open WatchUnlock on your Mac and choose Pair."

**Rules not exposed as settings** (fixed security behaviour):
- Requires a watch screen lock. Without one, the app shows "Set a screen lock to use Mac Unlock" and the keys refuse to work.
- On-wrist, bedtime and theater gates are always on.

---

## 4. Mac app

**One app**, `WatchUnlock.app` in /Applications. It contains:
- the menu bar UI
- the CryptoTokenKit extension
- the background agent, a login item via `SMAppService`
- the lock-screen overlay

### Menu bar (SwiftUI `MenuBarExtra`; the icon can be hidden)
```
⌚ Galaxy Watch — Ready              (or: Not nearby / Paused / Needs attention ⚠︎)
   Unlock with watch            ✓
   Pause for 1 hour
   ──────────
   Recent activity…
   Settings…
   ──────────
   Quit WatchUnlock
```
"Needs attention" appears when:
- Accessibility was revoked
- the card is unpaired from the login
- the watch is unreachable for more than 1 day
- the token configuration was dropped and couldn't be repaired

### Setup assistant (first run): a single window with a step list on the left
1. **Welcome.** How it works in one picture: touch the Mac → watch approves → unlocked. Honest notes:
   - "Anyone who touches your Mac while you're nearby wearing your unlocked watch will unlock it, just like Apple Watch."
   - "After a restart, enter your password once." FileVault and the first login can't use the watch, the same as Apple's Auto Unlock.
2. **Get the watch app.** A QR code or link to the Play Store listing or APK.
3. **Bluetooth permission.** The system prompt, triggered by a button.
4. **Pair.** The 6-digit code, confirmed on the watch. This step waits on the watch, so it shows "Open WatchUnlock on your watch → Pair new Mac".
5. **Create your watch card.** Automatic: the watch approves (one haptic) and the token registers.
6. **Link it to your login.** "macOS will ask for your password once." This runs `sc_auth pair` through a standard admin prompt (`osascript … with administrator privileges`). No privileged helper is needed.
7. **Allow typing on the lock screen (Accessibility).** A deep link to System Settings → Accessibility. The step watches `AXIsProcessTrusted()` and continues by itself once it's granted.
8. **Calibrate range** (section 2).
9. **Try it.** "Lock your Mac with ⌃⌘Q, then press any key." The assistant waits for the `UNLOCKED` event, then shows "You're set".

### Settings window
| Tab | Contents |
|---|---|
| General | Unlock with watch on/off · Launch at login · Lock-screen status pill (on) · Show reasons on lock screen · "Unlocked" toast on desktop (off) · Menu bar icon |
| Watch | Name, connection status, last seen · Range slider + live check + Recalibrate · Re-pair · Remove watch |
| Activity | The log (unlocks and refusals, with reason and RSSI), filterable · Export |
| Advanced | Diagnostics bundle · Repair card · **Uninstall…** |

**Uninstall** is a real flow. It removes the `sc_auth` pairing (admin prompt), deactivates the token, removes the login item and the keychain session key, and tells the user to remove the app from the watch. A leftover pairing is harmless but messy.

### Shipping without notarization
- **First launch:** Gatekeeper blocks it. The download page and a README walk through System Settings → Privacy & Security → **Open Anyway** (since macOS 15, right-click → Open no longer bypasses it).
- **Updates:** Sparkle with EdDSA signatures, which doesn't need notarization. Alternatively, a Homebrew cask.
- **Keeping permissions across updates:** sign every build with **one stable self-signed certificate**, never ad hoc. Accessibility and Bluetooth grants are tied to the signature's designated requirement, so ad-hoc builds would ask again after every update. This worked here with "WatchUnlock Local Signing". **To verify on a second Mac** that grants hold for a cert the user's Mac doesn't trust.
- Private API (SkyLight) is fine outside the App Store. If a macOS update breaks it, the overlay just doesn't show, and unlock still works.

---

## 5. Build order
1. **Protocol additions:** `UNLOCKED`, `LOCK`, away-alert event; link kept up 30 s after unlock.
2. **Agent overlay states** (section 1 table) and the activity log.
3. **Watch app UI:** status hero, tile, notifications with [Lock it], pause.
4. **Mac app shell:** menu bar, settings, and the setup assistant (wrapping the existing pair / register / sc_auth / calibrate steps).
5. **Range UX:** the slider, live check, and self-tuning.
6. **Packaging:** one bundle, `SMAppService` login item, stable self-signed signing, Sparkle, uninstall.
7. **Daytime battery and soak measurement** with wireless debugging off. This decides whether the onboarding asks for a battery optimization exemption.

## Open decisions
- Keep the link 30 s after unlock for [Lock it]? (Recommended: yes.)
- Away alerts on by default? (Recommended: yes, rate-limited.)
- Multiple Macs per watch in v1? (The protocol already uses per-pair keys, so mostly UI. Recommended: v1 supports several.)
- App name and icon.
