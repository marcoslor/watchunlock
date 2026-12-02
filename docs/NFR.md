# Non-functional requirements (NFR)

The app must not only work. It must also be quick enough to feel automatic, cheap on the watch's battery, and honest. Every limit lives in this table. A test that checks one cites its key. A change to a number needs the maintainer's sign-off (`scripts/check-rules.sh` flags it as R-CHECK-1).

Numbers marked **measured** come from the spike runs of 2026-11-16 on one Mac (macOS 26.3) and one watch (Galaxy Watch, Wear OS on API 36). See [research/spike-results.md](research/spike-results.md). A time budget is the measured worst case plus a margin, not a wish.

## Requirements

| Requirement | Limit (key) | Measured | Why | Enforced by |
|---|---|---|---|---|
| Unlock with the link up | `unlock_live_ms` = 3000 ms, input to desktop, p95 | 1.7–3.0 s (about 10 lock-screen runs) | Apple Watch Auto Unlock takes a couple of seconds. Past 3 s, people start typing their password. | lock-screen run (maintainer); UNLOCK-12 |
| Unlock from a dropped link | `unlock_cold_ms` = 5000 ms | 4.6 s (after 2.5 min locked) | The battery rule drops the link; the first unlock pays for the reconnect | lock-screen run; UNLOCK-12 |
| Approval round trip | `approve_ms` = 500 ms, link up, p95 | 110–460 ms | Most of the unlock is the lock screen settling, not the watch | `WatchUnlockAgent --latency` |
| Sign and ECDH round trips | `sign_ms` = 300 ms, `ecdh_ms` = 300 ms, p95 | sign p95 299 ms, ECDH p95 270 ms | macOS waits on both before the desktop shows | `--latency 50` |
| Reconnect | `reconnect_ms` = 2000 ms, p50 | 1.1–1.6 s | LOW_LATENCY advertising; BALANCED gave 8.7 s | `--latency` |
| Approval window | `approval_window_ms` = 15000 ms | – (safety limit) | Long enough for a slow lock screen, short enough that a hand-typed PIN later is refused | K1 (planned), `--approve-test` |
| Range clamp | `range_threshold_dbm` = −75 … −62 | calibrated −64 here (keyboard median −47) | Below −75, a next room can pass. Above −62, a lap or a turned back fails. | RANGE-2 |
| Watch floor | `watch_rssi_floor_dbm` = −80 | – (safety limit) | The watch refuses whatever the Mac's setting | RANGE-8 |
| Link after unlock | `link_after_unlock_ms` = 3000 ms | built | Battery | UNLOCK-14 |
| Link while locked and idle | `link_idle_locked_ms` = 30000 ms | built | Battery | UNLOCK-14 |
| Watch battery | `watch_drain_mah_per_h` = **[NEEDS CLARIFICATION]** | **not measured** | Needs a multi-hour run with wireless debugging off, the service on against off | soak (ROADMAP) |
| Service survival | `soak_success_pct` = 99 % of hourly probes over 8 h, screen off, on the wrist | **not measured** (R4) | Wear OS may kill or throttle a background service | soak (ROADMAP) |
| Gate reaction | `gate_change_ms` = 1000 ms, from a gate changing to advertising starting or stopping | built, event-driven | No unlock right after taking the watch off; no wasted advertising | WATCH-7 |
