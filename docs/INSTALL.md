# Installing WatchUnlock (without notarization)

The published Mac app is signed **ad hoc**: it carries no certificate and is not notarized by Apple, so anyone can download and run it, but macOS blocks it on first open. Its card extension and the app, whose own program also runs as the background agent, recognise each other by their exact code hashes instead of a certificate ([THREAT-MODEL.md](THREAT-MODEL.md), "Ad hoc builds").

## Mac (`WatchUnlock.app`)

**Before you replace an older install:** if your current WatchUnlock is from before the rename (its bundle identifier, shown by `mdls -name kMDItemCFBundleIdentifier /Applications/WatchUnlock.app`, isn't `io.github.marcoslor.watchunlock`), open it first and use **Settings → Troubleshooting → Uninstall…**. The new app can't remove the old app's login link or background agent, because they have other identifiers.

1. Download `WatchUnlock-<version>.dmg` from GitHub Releases and open it.
2. Drag `WatchUnlock.app` onto the **Applications** link in the window. Then eject the disk image.
3. Open `WatchUnlock.app` from Applications. macOS 15 and later (including macOS 26) say Apple could not verify it. Click **Done**. (Control-click → Open no longer skips this on macOS 15 and later.)
4. Open **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway** next to "WatchUnlock" was blocked. Enter your password, then click **Open Anyway** once more.

   Or, in Terminal, remove the download quarantine and open the app normally:

   ```sh
   xattr -dr com.apple.quarantine /Applications/WatchUnlock.app
   ```

5. Follow the guided setup window:
   - **Pair:** allow Bluetooth when asked, open WatchUnlock on your watch, tap **Pair a Mac**, and confirm the 6-digit code.
   - **Link to your login:** tap once on your watch, then enter your Mac password when macOS asks. It asks twice: once for WatchUnlock, once for macOS's own smart-card pairing.
   - **Allow typing:** click **Open System Settings** and turn on **WatchUnlock** under Accessibility, so it can submit the placeholder PIN at the lock screen.
   - **Try it:** lock with **⌃⌘Q** and press any key.

### After each update

An ad hoc app has a new code hash in every release, and macOS ties its permissions to that hash. So after replacing the app with a new version:

- Do steps 3–4 again for the new download.
- Allow **Bluetooth** again when asked.
- Grant **Accessibility** again: under **System Settings → Privacy & Security → Accessibility**, select WatchUnlock and remove it with **−** (the entry belongs to the old version), then click **Open System Settings** in WatchUnlock and turn the new entry on.
- Choose **Always Allow** when WatchUnlock asks for its keychain item. **Allow** works only once, so it would ask again at the next unlock.

## Watch (Wear OS APK)

1. Enable **ADB debugging** on your watch (Settings → Developer options).
2. Install the APK from GitHub Releases:

   ```sh
   adb -s <watch-serial> install -r WatchUnlock-v<version>-wearos.apk
   ```

3. Open **WatchUnlock** on your watch and allow **Nearby devices** and **Notifications** when prompted.

## Uninstalling

Open **WatchUnlock** → **Settings**, and under **Troubleshooting** click **Reset WatchUnlock…**. WatchUnlock first removes the `sc_auth` login link, which needs your password once. Only after that does it remove the background agent, the login item, the pairing keys and its settings, and setup starts over. If you cancel the password prompt, nothing is removed. Then quit WatchUnlock, move it to the Trash, and uninstall WatchUnlock from your watch.
