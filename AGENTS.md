# WatchUnlock

Unlock a Mac's lock screen with a Wear OS watch. `docs/PROTOCOL.md` (the BLE wire) and `docs/ARCHITECTURE.md` are the contract. If code and doc disagree, the doc wins, or you propose a doc change.

## Never trade away
- **The keys stay on the watch.** The login and wrap private keys are made in the watch's Android Keystore and never leave it: never sent, logged, exported or backed up. The Mac holds public keys and the pairing session key only.
- **The watch decides, every time.** A signature or key agreement needs an approval from the last 15 s. The watch approves only while it is on a wrist, unlocked, and not in bedtime, theater or battery-saver mode. These gates are rules, not settings.
- **Nothing types unless the watch said yes.** The Mac types the throwaway PIN only at the lock screen, and only after an approval for that attempt.
- **Lock screen only.** Never approve, type or sign for an admin prompt, sudo, a Keychain prompt or any other authorization. Never edit `/etc/pam.d`, the authorization database or `/Library/Security`.
- **Uninstall undoes every change to the login.** Setup adds one `sc_auth` pairing for our own card. Nothing else about how the Mac signs in changes.
- **Pairing needs a person.** The 6-digit code is compared on both screens and confirmed on the watch. Nothing pairs silently.
- **Logs carry ids, counts, states, durations, RSSI and error codes only.** Never key material, session keys, nonces, MACs, the PIN, or the names of people, Macs or watches.

## Practices
- Behaviour lives in `docs/specs/<surface>.md` rows with stable IDs. A behaviour change updates its row in the same commit, and its test names the ID. A missing requirement is marked `[NEEDS CLARIFICATION]` and asked, not invented.
- Modes, retries, handshakes and lifecycles are one explicit state machine: a pure `(state, event) -> (state, actions)` with exhaustive cases and every transition tested.
- A bug gets a failing test first. Never weaken, skip or rewrite a check to make it pass.
- A change rewrites the docs it makes inaccurate.
- No new dependency without asking. No backward compatibility before 1.0, but every wire change is documented in PROTOCOL.md and bumps the protocol version.
- Name other products only to compare ("like Apple Watch Auto Unlock"), never in the app's name, icon or UI.
- Work found outside your task becomes an issue, not an unasked fix.
- Changes reach `main` through a branch and a review.

## Safety on a real Mac and watch
- While our card is registered and paired, and anything can type at the lock screen, a key press may unlock the Mac. Never leave that state unattended with the watch gates off. After a test with the spike tools, run `smartcard-poc/stop-test.sh`. To stop the installed `WatchUnlock.app`, turn off **Unlock with Watch** in its menu; `WatchUnlock --card-off` removes only the card.
- Only the maintainer runs `sc_auth`, `sudo`, `security authorizationdb`, lock-screen tests and sleep tests, never an agent on its own.
- The spike tools and the installed app share `~/Library/Application Support/WatchUnlock/`. `stop-test.sh` writes there, so it also turns off typing for the installed app: say so when you run it.
- `SmartCardPoc --deactivate` removes the card and keeps its keys. `--remove` deletes the keys, which then needs a new pairing.
- Use `adb -s <the watch's serial>` only. Every other serial is someone's phone. Install only this project's app on the watch, and change no system setting.

Tests and what "done" covers: `docs/CONTRIBUTING.md`. Any UI: `docs/UX.md` and `docs/DESIGN.md`.
