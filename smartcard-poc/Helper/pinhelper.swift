// pinhelper — POC "watch stand-in": when the Mac wakes while the screen is
// locked, type a throwaway PIN ("x") + Return into the lock screen. The PIN is
// not a secret: the smart card token ignores it. In the product, this step only
// runs after the watch approves, and the watch's signature is what authorizes.
//
// Trigger: user activity while locked (the HID idle timer drops back to ~0),
// i.e. "press a key to unlock". macOS does not deliver screensDidWake while
// the screen is locked, so that notification can't be used.
//
// Usage: pinhelper [--sleep-on-lock]
//   --sleep-on-lock  turn the display off 3 s after locking, so the next key
//                    press is a real "wake to unlock", like Apple Watch.
import AppKit
import ApplicationServices
import IOKit

setvbuf(stdout, nil, _IOLBF, 0)
func log(_ s: String) { print("\(Date()) \(s)") }

let sleepOnLock = CommandLine.arguments.contains("--sleep-on-lock")
let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
log("accessibility trusted: \(trusted)")

var locked = false
var typing = false

func key(_ code: CGKeyCode) {
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
    usleep(15_000)
    CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
    usleep(15_000)
}

func typePIN() {
    guard locked, !typing else { return }
    typing = true
    log("wake while locked -> typing throwaway PIN")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
        key(7)   // kVK_ANSI_X
        key(36)  // kVK_Return
        log("typed x + Return")
        typing = false
    }
}

let dnc = DistributedNotificationCenter.default()
dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
    locked = true
    log("screen locked")
    if sleepOnLock {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard locked else { return }
            log("display -> sleep")
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            p.arguments = ["displaysleepnow"]; try? p.run()
        }
    }
}
dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
    locked = false
    log("screen unlocked")
}
/// Seconds since the last real keyboard/mouse event (IOHIDSystem HIDIdleTime).
func hidIdleSeconds() -> Double {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    defer { IOObjectRelease(service) }
    guard service != 0,
          let v = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return .infinity }
    return v.doubleValue / 1_000_000_000
}

var lastIdle = 0.0
var lastAttempt = Date.distantPast
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    let idle = hidIdleSeconds()
    defer { lastIdle = idle }
    // Activity after at least 1.5 s of quiet, while locked, at most every 5 s.
    if locked, idle < 0.3, lastIdle >= 1.5, Date().timeIntervalSince(lastAttempt) > 5 {
        lastAttempt = Date()
        log("user activity while locked (idle was \(String(format: "%.1f", lastIdle)) s)")
        typePIN()
    }
}
log("pinhelper running (sleepOnLock=\(sleepOnLock))")
RunLoop.main.run()
