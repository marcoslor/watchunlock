# WatchUnlock

Unlock your Mac's lock screen with your Wear OS watch, like Apple Watch Auto Unlock. You touch the Mac while you wear your unlocked watch. The Mac unlocks, and a line says "Your Galaxy Watch8 unlocked this Mac".

## How it works

The watch acts as a smart card for your Mac.

- **The card's keys are made on the watch** and never leave it. The Mac keeps only public keys and the pairing key.
- **When you touch your locked Mac,** the Mac checks that the watch is in the room and asks it to approve.
- **The watch says yes** only if it's on your wrist and unlocked, and not in bedtime, theater or power saving mode.
- **Then the Mac adds the card for a few seconds,** and macOS signs you in with it. The watch does the signing. Then the card goes away again.
- **Touch ID and your password always keep working.** The rest of the time there is no card, so the lock screen, admin prompts and `sudo` behave exactly as before.

An earlier design kept the card registered all the time. That made every admin prompt and `sudo` ask for the card's PIN instead of your password, so the card is now there only during an unlock.

Details: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

🔒 Always:
- Lock screen only: never admin prompts, `sudo` or Keychain prompts.
- No accounts, no phone app, no cloud.
- Reset puts your login back as it was; then the app can go to the Trash.

Known limits:
- After a restart, the first login still needs your password.
- Bluetooth signal strength tells "in the room" from "far away", but not one metre from three.
- Anyone who touches your Mac while you're nearby, wearing your unlocked watch, can unlock it.

## Requirements

- **Mac:** macOS 26 or later on Apple Silicon. The background agent is built for arm64 only. Intel Macs aren't supported.
- **Watch:** Wear OS 4 (API 33) or later, with Bluetooth LE. Tested on a Galaxy Watch (Wear OS, API 36).
- **To build:** Xcode with the macOS 26 SDK, and the Android SDK with JDK 17.

## Install from source

This is the default path when you clone the repository. It needs no Apple Developer Team ID.

### 1. Build the Mac app

```sh
macos/build.sh
```

The script builds `WatchUnlock.app`, whose own program also runs as the background agent, with its card extension, and signs both with one certificate. The app lands in `macos/build/Release/WatchUnlock.app`. Move it to `/Applications`.

Sign with the same self-signed certificate every time. If the signature changes, macOS forgets the Accessibility and Bluetooth access you granted, and asks again for keychain access. The script uses the certificate named **WatchUnlock Local Signing**. Without it, the script signs ad hoc and warns you; `WATCHUNLOCK_AD_HOC=1 macos/build.sh` signs ad hoc even when you have one. An ad hoc build still works: the agent pins the card extension's code hash (UNLOCK-18).

#### Create a signing certificate (once)

1. Open **Keychain Access** and choose **Keychain Access → Certificate Assistant → Create a Certificate…**
2. Name: `WatchUnlock Local Signing`. Identity Type: **Self-Signed Root**. Certificate Type: **Code Signing**.
3. Click **Create**, then **Done**. It goes into your login keychain.

To use a certificate with another name:

```sh
WATCHUNLOCK_SIGNING_IDENTITY="<your certificate name>" macos/build.sh
```

### 2. Build and install the watch app

1. On the watch, turn on **ADB debugging** (Settings → Developer options).
2. Build the app:

   ```sh
   cd watch-app
   export JAVA_HOME=<path to JDK 17>
   ./gradlew assembleRelease
   ```

3. Find your watch's serial with `adb devices`. Install with that serial only, so the app can't land on another device:

   ```sh
   adb -s <the watch's serial> install -r app/build/outputs/apk/release/app-release.apk
   ```

4. Open **WatchUnlock** on the watch. Allow **Nearby devices** and **Notifications** when it asks.

The Android SDK path is read from `watch-app/local.properties`. More in [watch-app/README.md](watch-app/README.md).

### 3. Run setup on the Mac

Open `WatchUnlock.app`. macOS warns about it the first time (see the limitations below). The setup window then walks you through these steps:

1. **Pair:** allow Bluetooth. On the watch, tap **Pair a Mac**. Tap ✓ on your watch if it shows the same code as the Mac.
2. **Link to your login:** your watch taps once to approve. macOS then asks for your admin password once. Setup adds one `sc_auth` pairing for the card. Nothing else about how the Mac signs in changes.
3. **Allow typing:** grant Accessibility. After your watch approves, WatchUnlock types a placeholder PIN on the lock screen. The PIN means nothing: the watch's signature is what unlocks the Mac.
4. **Try it:** lock your Mac with ⌃⌘Q, then press any key.

To install a published release instead of building, see [docs/INSTALL.md](docs/INSTALL.md). Releases are signed ad hoc and not notarized; `scripts/build-dmg.sh` builds one (`dist/WatchUnlock-<version>.dmg`).

## Limitations of a self-signed build

- **One keychain prompt after each rebuild or update.** macOS asks once whether the background agent may use the WatchUnlock keychain item. Choose **Always Allow**. The agent asks at start, while you're at the desktop, never first at the lock screen.
- **The agent runs as a user LaunchAgent.** macOS won't start a self-signed agent as a managed login item, so WatchUnlock installs it in `~/Library/LaunchAgents` instead (MAC-13). Reset removes it.
- **Gatekeeper warns on first open.** Open **System Settings → Privacy & Security** and click **Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/WatchUnlock.app`.
- **An ad hoc build (the published release) asks again after every update** for Bluetooth, Accessibility and the keychain item, because macOS ties them to the code hash, which changes each release ([docs/INSTALL.md](docs/INSTALL.md)).
- **Replacing an install from before the rename** needs **Settings → Troubleshooting → Uninstall…** in the old app first (newer builds call it **Reset WatchUnlock…**).
- A build signed with an Apple Developer ID would remove the keychain prompts.

## Uninstall

1. In WatchUnlock, open **Settings → Troubleshooting → Reset WatchUnlock…**. It removes:
   - the `sc_auth` pairing (one admin prompt), first;
   - then, only once that worked, the background agent, the login item, the pairing key, the watch's certificates and the settings. Setup starts over.
2. Quit WatchUnlock and move it to the Trash.
3. Remove WatchUnlock from your watch too, from the watch or with `adb -s <the watch's serial> uninstall io.github.marcoslor.watchunlock`.

If you cancel the admin prompt, nothing is removed. If you stop in the middle of setup, after Link to your login, click **Remove Watch…** in the setup window first, which removes the `sc_auth` pairing.

Reset is the only way to undo the login link: removing the `sc_auth` pairing needs the app's admin prompt. Don't just delete `WatchUnlock.app`, or the pairing and the background agent stay behind.

## Safety

If anything goes wrong, Touch ID and your password still unlock the Mac. Your password is the way in after a restart, when Touch ID is off.

To stop WatchUnlock at once:

- Turn off **Unlock with Watch** in the menu bar item or in Settings. The agent stops asking and typing.
- Or remove the card from a terminal, for example over SSH. This leaves the `sc_auth` pairing in place, and the lock screen goes back to asking for your password:

  ```sh
  /Applications/WatchUnlock.app/Contents/MacOS/WatchUnlock --card-off
  ```

If you run the spike tools in `smartcard-poc/` instead of `WatchUnlock.app`, `smartcard-poc/stop-test.sh` turns typing off and removes the card.

To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Docs

| | |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) · [docs/PROTOCOL.md](docs/PROTOCOL.md) | how the Mac and the watch work; the Bluetooth wire |
| [docs/UX.md](docs/UX.md) | what you see, v0 |
| [docs/specs/](docs/specs/README.md) | requirements with IDs and their proofs |
| [docs/INSTALL.md](docs/INSTALL.md) | installing a published release |
| [docs/NFR.md](docs/NFR.md) | speed, battery and range limits, measured |
| [docs/ROADMAP.md](docs/ROADMAP.md) | status and what's next |
| [SECURITY.md](SECURITY.md) · [docs/THREAT-MODEL.md](docs/THREAT-MODEL.md) | reporting a vulnerability; threat model |
| [docs/research/](docs/research/spike-results.md) | the feasibility spikes and their measurements |
| [CONTRIBUTING.md](CONTRIBUTING.md) · [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md) | contributing; tests and tiers. The code is written with AI agents under human review ([AGENTS.md](AGENTS.md)) |
| [CHANGELOG.md](CHANGELOG.md) | what changed in each version |

## Repository layout

| Path | What |
|---|---|
| `macos/` | Mac app (`WatchUnlock.app`, whose own executable also runs as the background agent, bundling `WatchUnlockToken.appex`) |
| `smartcard-poc/` | Shared Mac core, agent (`LockMachine`, BLE, typing), spike app, probes and checks |
| `watch-app/` | Wear OS app: Bluetooth server, Keystore keys, gates, pairing and Wear UI |
| `docs/` | the contract, the specs, the install guide and the research |
| `scripts/` | rule checker (`check-rules.sh`), Mac test runner (`test-mac.sh`), release packager (`build-dmg.sh`, `package-release.sh`) |

## License

Source-available under the [Functional Source License 1.1, Apache 2.0 future license](LICENSE) (FSL-1.1-ALv2): use, change and share it for anything except a competing product or service. Each release becomes Apache 2.0 two years after it is published.
