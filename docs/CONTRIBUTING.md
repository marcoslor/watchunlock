# Contributing: tests, tiers and what "done" covers

The rules every change follows are in [AGENTS.md](../AGENTS.md). This page is the detail behind them.

## Toolchain and dependencies

- **Watch:** JDK 17 and the Android SDK (platform 36), Kotlin 2.1.20 with the Compose compiler plugin, with `minSdk` 33 and `targetSdk` 36.
- **Mac:** Xcode with Swift 6.4 and the macOS 26 SDK. Tested on macOS 26.3.
- **Allowed dependencies:**

  | Part | Allowed |
  |---|---|
  | Watch | the Android framework, Wear Compose Material 3 (`compose-material3`, `compose-foundation` 1.6.2) and `activity-compose` 1.10.0 |
  | Mac | system frameworks only |
  | Tools | Python 3.9 standard library, bash |

  Sparkle is a proposal in ROADMAP.md, not yet allowed. Wear Compose 1.7 needs compileSdk 37 and AGP 9.1.

## Test tiers, cheapest first

A check runs in the cheapest tier that can see the defect.

| Tier | What | Command |
| --- | --- | --- |
| 0 | Rules a script can see | `scripts/check-rules.sh --base $(git merge-base HEAD main)` (its own tests: `scripts/test-check-rules.sh`) |
| 1 | K1, the watch's JVM unit tests (protocol vectors, request auth) | `cd watch-app && ./gradlew -q :app:testDebugUnitTest` |
| 1 | K2, Mac unit checks (protocol vectors and rejections, the lock machine and its card lifecycle, the XPC policy) | `bash scripts/test-mac.sh` |
| 2 | Mac ↔ watch over BLE, Mac unlocked | `WatchUnlockAgent --auth-test`, `--latency 50`, `--approve-test`, `--rssi-probe` (needs the watch) |
| 3 | The lock screen | the maintainer only: `smartcard-poc/real-unlock-test.sh` |

## Test rules

- **A reported bug gets a test first:** a check that fails on the current code and passes with the fix, with both runs in the report.
- **Protocol changes** update the cross-language vectors in `ProtocolTest.kt`, and the Swift side checks the same bytes.
- **State machines** are tested transition by transition, against the table in their spec.
- **Visual-only fixes** are proved with before and after captures of the real render, in dark and in light.
- **NFRs are tested like features:** limits live only in `docs/NFR.md`.
- **The maintainer signs off** any change to a product default, an NFR limit, a gate or a check's strictness, and any new suppression or skipped test.
- A test that waits has its own bound.

## Done means every surface

The commonest defect is a change that works only on the tested path. A report says how each entry was handled; "n/a" counts, silence doesn't.

- **Entry points:** the lock screen (key, trackpad, lid), the menu bar item, Settings, the setup window, the watch app and its notification, all through one shared function.
- **Apps:** the Mac app, the agent, the token extension and the watch app. A wire change touches PROTOCOL.md, the watch and the Mac together.
- **Watch states:** ready; off the wrist; locked; bedtime, theater or battery saver; paused; out of range; unreachable; not paired.
- **Mac states:** locked with the display on and asleep; lid closed with an external keyboard; just restarted; Bluetooth off; another user account.
- **Reverse states:** every way in has a visible way out.
- **Docs:** rewrite whatever the change makes inaccurate; don't append.

## Versions and releases

- **SemVer, 0.x.** One version covers the Mac app and the watch app, because they ship together. It lives in `VERSION`. The builds don't read it yet (ROADMAP v0 step 6).
- **The wire protocol has its own version,** byte 2 of every frame (PROTOCOL.md, "Versioning").
- **Trunk-based:** short branches, and a pull request into protected `main`.
- **A release is a tag `vX.Y.Z`** with GitHub release notes, the watch APK and the Mac app.
- **The maintainer signs releases.** A build from source is signed with your own certificate. It can't update a release build, and it needs Accessibility granted again.

## Process

- Work starts from an issue that states the goal and the checks that prove it.
- Small steps, one commit per finished step, checks green before each commit.
- A pull request leads with the outcome, then the check output.
- Spec changes go through `.agents/skills/spec-review/SKILL.md`.
