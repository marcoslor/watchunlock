# Security policy

WatchUnlock unlocks a Mac's lock screen with a Wear OS watch. It adds a smart card to your macOS login. The card's private keys live only on the watch. The Mac and the watch talk over Bluetooth LE, with every request authenticated by a key made at pairing. A bug here can unlock someone's Mac, so security reports matter more than anything else.

## Report a vulnerability privately

Use GitHub's private advisory form for this repository:

1. Open the **Security** tab of this repository.
2. Choose **Report a vulnerability**.
3. Fill in the form.

Please do not open a public issue, pull request or discussion for a vulnerability. Please do not post it anywhere public before a fix exists.

There is no email address for reports. The advisory form is the only channel.

## What to include

- What you found, and what an attacker gains by using it.
- The attacker's position:
  - in Bluetooth range;
  - at the Mac while its owner is away;
  - at the Mac while the owner is nearby;
  - another process on the Mac;
  - another app on the watch;
  - or something else.
- Steps to reproduce, or a short proof of concept.
- The commit you tested (`git rev-parse HEAD`), the watch model and Wear OS version, and the Mac model and macOS version.

Do not include private keys, session keys or Keychain items from a device you do not own.

## In scope

- **Pairing:** the 6-digit code, the watch's commitment, the session key derivation, and the rules that refuse unpaired peers (docs/PROTOCOL.md, "Pairing").
- **The BLE transport:**
  - the HMAC on every request;
  - the timestamp window and the nonce replay cache;
  - anything the watch answers without authentication.
- **The approval rules:**
  - the 15 s approval window;
  - the on-wrist, unlocked, bedtime, theater and battery-saver gates;
  - the RSSI threshold;
  - any way to get a signature or key agreement without them.
- **The Mac agent and the token extension:**
  - who can connect to the agent's XPC service and what a caller can make it do;
  - when the agent types at the lock screen.
- **Key handling:** the watch's Keystore keys, the session key in the Mac's Keychain, and anything that writes key material to a file or log.
- **Setup and Uninstall:** the `sc_auth` pairing, and anything left behind after Uninstall.
- **Logging rules:** a log line that carries key material, a nonce, a MAC, the PIN, or a person's, Mac's or watch's name breaks the rule in AGENTS.md.

## Known limits (documented, not bugs)

- **Someone at your Mac while you are nearby,** wearing your unlocked watch, can unlock it by touching it. Apple Watch Auto Unlock works the same way.
- **RSSI is not a distance bound.** It separates "in the room" from "far away or behind a wall", not 1 m from 3 m. A relay that forwards the BLE link across a distance defeats it. Reports that beat a documented mitigation are in scope. The bare existence of relaying is not.
- **After a restart, the first login needs your password.** FileVault and the first login can't use the watch.

## Out of scope

- A Mac or a watch that is already compromised, or root on either.
- Physical access to an unlocked watch that is on its owner's wrist.
- Weaknesses in macOS, Wear OS, CryptoTokenKit or Android Keystore, unless WatchUnlock makes them worse. Report those to their owners.
- Denial of service by someone who can jam Bluetooth.

## Supported versions

WatchUnlock is pre-release. There are no releases. Only the `main` branch is supported. A fix lands on `main`. Nothing is backported.

## What to expect

This project has one maintainer. Reports are handled on a best-effort basis, with no fixed response time. There is no bug bounty and no payment.

When a report is valid, the aim is to fix it on `main`, then publish the advisory and credit you if you want to be credited. If you plan to publish your own write-up, say so in the report and we will agree a date.
