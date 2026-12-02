# Installing WatchUnlock (without notarization)

WatchUnlock ships signed with a self-signed certificate and is not notarized by Apple. On first launch macOS Gatekeeper blocks unsigned or unnotarized apps from the internet.

## Mac (`WatchUnlock.app`)

1. Download `WatchUnlock-v<version>-macOS.zip` from GitHub Releases and unzip it.
2. Move `WatchUnlock.app` into `/Applications`.
3. Try to open `WatchUnlock.app` once; macOS shows a Gatekeeper warning. Click **Done** (or **OK**).
4. Open **System Settings → Privacy & Security**, scroll to the **Security** section, and click **Open Anyway** next to `"WatchUnlock" was blocked`.
5. Confirm **Open** and follow the guided setup window:
   - **Pair:** allow Bluetooth when asked, open WatchUnlock on your watch, tap **Pair a Mac**, and confirm the 6-digit code.
   - **Link to your login:** tap once on your watch, then enter your Mac password once to add your watch to your login.
   - **Allow typing:** grant Accessibility access so WatchUnlock can submit the placeholder PIN at the lock screen.
   - **Try it:** lock with **⌃⌘Q** and press any key.

## Watch (Wear OS APK)

1. Enable **ADB debugging** on your watch (Settings → Developer options).
2. Install the APK from GitHub Releases:

   ```sh
   adb -s <watch-serial> install -r WatchUnlock-v<version>-wearos.apk
   ```

3. Open **WatchUnlock** on your watch and allow **Nearby devices** and **Notifications** when prompted.

## Uninstalling

Open **WatchUnlock** → **Settings**, and under **Troubleshooting** click **Uninstall…**. WatchUnlock first removes the `sc_auth` login link, which needs your password once. Only after that does it remove the background agent, the login item and the pairing keys. If you cancel the password prompt, nothing is removed. Then uninstall WatchUnlock from your watch.
