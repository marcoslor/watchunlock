# Comparison: RecognizeMe (stored password + typing)

> Read 2026-12-02 from `github.com/RyouDYFZ/RecognizeMe` (GPL-3.0): README, `Packaging/scripts`, `EscrowSecretVault.swift`, `LockScreenPasswordInjector.swift`, `AgentPermissionsAndLoginItem.swift`. No code is copied from it.

RecognizeMe unlocks a Mac with face recognition. It's the main alternative to our design: it keeps the account password on the Mac and types it.

## How it unlocks

1. Setup saves the macOS login password in the Keychain (`AfterFirstUnlockThisDeviceOnly`, not synced). Face templates are AES-256-GCM files.
2. A login item (`SMAppService.mainApp`) watches for the lock screen, shows a notch HUD on a SkyLight space (private API), and runs the camera.
3. On a face match it checks, fail-closed: the session is locked; the focused element is an `AXSecureTextField`, enabled and empty; its owner passes `anchor apple and identifier "com.apple.loginwindow"`; no modifier key is held. It never reads the field's value.
4. It types the password as per-character Unicode events, then Return. loginwindow verifies the real password.

## Against ours

| | RecognizeMe | WatchUnlock |
|---|---|---|
| What macOS verifies | the account password | a signature (key-1) and ECDH (key-2) from the watch, through our CryptoTokenKit card |
| Secret on the Mac | the password | none; the private keys stay on the watch |
| Typed | the real password | a throwaway PIN |
| Agent broken | the stock password field still works | locked out except Touch ID while the card is present (UNLOCK-5) |
| Password change | must be re-entered | nothing to do |
| Signing | Developer ID + notarization workflow, `.pkg` | self-signed |

## What we took

- The pre-typing focus check, as UNLOCK-24 (`TypingTarget`).
- The lesson that leaving the stock lock screen untouched by default is what makes a broken install harmless (UNLOCK-5 open question).
