# Design system (v0)

The companion to [UX.md](UX.md) (flows and copy). This file is prescriptive: use these exact APIs and values. If something isn't specified here, use the platform default and don't invent styling.

## 1. macOS (macOS 26, SwiftUI first)

| Token | Value |
|---|---|
| Spacing | 4 · 8 · 12 · 16 · 24 · 32 (use only these) |
| Radii | window content 26 · card 20 · row 14 · setup section 12 · inside a section 6 · the toast `Capsule()` |
| Type | setup step titles `.title.bold()` · body `.body` · a step's one line `.body` + `.secondary` · helper and error text `.callout` + `.secondary` · the code `.system(size: 48, weight: .semibold).monospacedDigit()`, grouped "123 456" |
| Colour | `Color.accentColor`, `.primary/.secondary/.tertiary`, and system `.green/.orange/.red` for state only. No hard-coded colours. |

**Glass:** Liquid Glass only for floating things and controls: the toast and buttons. Never glass on glass, and never on content. Buttons: the one primary action per step uses `.glassProminent` with `.controlSize(.large)`. Everything else uses `.glass`. The setup window's footer buttons share one `GlassEffectContainer`.

**Setup window (MAC-19):** 620 × 548 pt, titled "Set Up WatchUnlock", one step at a time like Apple's setup assistants (`SetupFlowView`):
- Top: "Step N of 6" in `.callout` + `.secondary` over six 7 pt dots; the current one is a 22 pt capsule, done ones the tint at 45 %, later ones `.quaternary`.
- Then a 56 pt hero symbol (`.hierarchical`, the tint; green for success; `.multicolor` warning for a pairing problem), the title and the step's one line, centred.
- Content: grouped sections like a System Settings form (`.background.secondary` fill, a hairline `.separator` border, inset dividers), rows of a symbol, a line and a `.callout` helper line. Waits are a small `ProgressView` row; problems are an orange `exclamationmark.triangle.fill` line under the section.
- Footer: Back or Remove Watch… at the leading edge, secondary then primary at the trailing edge.
- Motion: the pairing symbol's `.variableColor.iterative` while looking, a `.bounce` on You're set, an opacity cross-fade between steps. All off under Reduce Motion. Every symbol is decorative (`accessibilityHidden`) or labelled.
- Offscreen renders for review: `macos/Tests/render-setup.sh` (the buttons draw as their bordered stand-ins there, as the window server draws glass).

**The toast (UNLOCK-9):**
- A non-activating `NSPanel`: borderless, `ignoresMouseEvents`, at `.statusBar` level, joining all spaces and full-screen spaces.
- Its content is an `NSGlassEffectView` capsule, 36 pt tall, with 16 pt horizontal padding. Inside, an HStack (spacing 8): the `lock.open.fill` symbol (`.hierarchical`) and the sentence in `.callout.weight(.medium)`, single line, truncated in the middle past 420 pt.
- Position: centred on `NSScreen.main`, 8 pt below the menu bar.
- Motion: opacity only. 0.2 s in (`.easeOut`), 2.5 s hold, 0.3 s out (`.easeIn`).
- Reduce Transparency: a solid `.windowBackground` fill.
- Never use a symbol that depicts a specific product: SF Symbols marks `applewatch` as usable only to refer to Apple Watch.

**Menu bar glyphs (MAC-1):**

| State | Symbol |
|---|---|
| Ready | `lock.open` |
| Not nearby | `lock` |
| Paused | `lock.slash` |
| Needs attention | `lock.trianglebadge.exclamationmark` |

These are template images, so they follow the menu bar's appearance.

## 2. Wear OS (round, Material 3)

- **Layout:** scrolling lists with round-safe padding, following the bezel or crown, and swipe right to go back (CONV-WEAR-01, -02). A full-screen confirm for pairing and Remove.
- **Type:** the system's display, title and body styles, following the system font size. The pairing code in a monospaced display style, grouped "123 456".
- **Colour:** the system theme. The status line's icon tint is green for ready and the default colour otherwise. Nothing is shown by colour alone.
- **Haptics:** the screens keep the platform's own (Material 3 toggles, bezel or crown ticks), as Wear OS has them.
- **The unlock haptic** is the app's only vibration of its own. It must feel like a lock opening, be distinct from the system's notification buzz and from UI haptics, and be the same every time. The default is B, the latch; the candidates stay below so the pick can be confirmed on the watch (WATCH-5).

  Each uses `VibrationEffect.Composition` where `areAllPrimitivesSupported` is true, and otherwise the waveform fallback with the same rhythm.

  | Candidate | Feel | Composition | Waveform fallback (ms / amplitude) |
  |---|---|---|---|
  | A "da-DUM" | a light beat, then a firm one | `TICK` 0.5, then `CLICK` 1.0 after 70 ms | 0/20/70/40 · 0/90/0/255 |
  | B "rise and click" | a swell that ends in a click, like a latch | `QUICK_RISE` 0.6, then `CLICK` 1.0 after 30 ms | 0/120/30/40 · 0/40→200 ramp/0/255 |
  | C "double knock" | two equal knocks | `THUD` 0.8, then `THUD` 0.8 after 110 ms | 0/30/110/30 · 0/200/0/200 |
- **The ongoing notification:** the monochrome lock glyph `ic_stat_unlock`, on a channel with `IMPORTANCE_MIN`.

**Components (Wear Compose Material 3, `androidx.wear.compose:compose-material3`):**

| Need | Component |
|---|---|
| Every screen | `AppScaffold` (time text) and `ScreenScaffold` (scroll indicator, edge button) |
| Lists | `TransformingLazyColumn` with `SurfaceTransformation`, bezel or crown scrolling |
| Titles | `ListHeader` |
| The one next step on a screen | `EdgeButton` (Continue, Cancel, Try again) |
| Home's fix (Allow, Screen lock settings, Pair a Mac) | `Button` |
| Other rows ({Mac}, About, Pair a different Mac, Remove) | `FilledTonalButton`; Remove in the error colour |
| Pause | `SwitchButton` |
| Pairing code, Replace {old Mac}?, Remove {Mac}? | `AlertDialogContent` full screen, ✓ and ✕ |
| The 120 s pairing window | `CircularProgressIndicator` with the time left inside |
| About | `TitleCard` |
| Swipe right | `SwipeToDismissBox`, showing the screen Back leads to |

- **Colour:** `dynamicColorScheme` (Wear OS 5+ with dynamic theming on), else a green-teal fallback scheme (`WatchTheme.kt`).
- **Type, shapes, motion:** the Material 3 defaults. The status line is `titleLarge`; the pairing code is `displayMedium` monospaced and shrinks only if the font size makes it too wide.
- **The status icon** is the lock glyph, above the line.
