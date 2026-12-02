// LockOverlay spike: can a user process draw over the macOS lock screen?
//
// Uses private SkyLight calls (as in the open-source SkyLightWindow approach):
// create a window-server space with a very high absolute level, show it, and
// move our window into it. Shows "Unlocking with Galaxy Watch…", a spinner
// (Core Animation, render-server driven) and an fps counter driven by the
// display link (measures app-driven redraw rate).
//
//   LockOverlay            wait for the screen to lock, show for 20 s (or until unlock)
//   LockOverlay --now [S]  show immediately for S seconds (default 5)
import AppKit
import QuartzCore
import IOKit.pwr_mgt

// MARK: - SkyLight (private)
typealias ConnFn = @convention(c) () -> Int32
typealias SpaceCreateFn = @convention(c) (Int32, Int32, Int32) -> Int32
typealias SetLevelFn = @convention(c) (Int32, Int32, Int32) -> Int32
typealias SpacesFn = @convention(c) (Int32, CFArray) -> Int32
typealias AddWinFn = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
typealias DestroyFn = @convention(c) (Int32, Int32) -> Int32

let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
func sym<T>(_ name: String, _ t: T.Type) -> T? {
    guard let sl, let p = dlsym(sl, name) else { print("SkyLight: missing \(name)"); return nil }
    return unsafeBitCast(p, to: t)
}
let SLSMainConnectionID = sym("SLSMainConnectionID", ConnFn.self)
let SLSSpaceCreate = sym("SLSSpaceCreate", SpaceCreateFn.self)
let SLSSpaceSetAbsoluteLevel = sym("SLSSpaceSetAbsoluteLevel", SetLevelFn.self)
let SLSShowSpaces = sym("SLSShowSpaces", SpacesFn.self)
let SLSHideSpaces = sym("SLSHideSpaces", SpacesFn.self)
let SLSSpaceAddWindowsAndRemoveFromSpaces = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWinFn.self)
let SLSSpaceDestroy = sym("SLSSpaceDestroy", DestroyFn.self)

func ts() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date()) }
func say(_ s: String) { print("\(ts()) \(s)"); fflush(stdout) }

// MARK: - Overlay
final class Overlay: NSObject {
    let window: NSWindow
    let fpsLabel = NSTextField(labelWithString: "– fps")
    let title = NSTextField(labelWithString: "Unlocking with Galaxy Watch…")
    var frames = 0
    var fpsSamples: [Int] = []
    var lastFpsTick = CACurrentMediaTime()
    var space: Int32 = 0
    var cid: Int32 = 0
    var link: CADisplayLink?

    override init() {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.canBecomeVisibleWithoutLogin = true
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        root.wantsLayer = true
        window.contentView = root

        let w: CGFloat = 460, h: CGFloat = 92
        let pill = NSView(frame: NSRect(x: (screen.frame.width - w) / 2, y: screen.frame.height * 0.30, width: w, height: h))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        pill.layer?.cornerRadius = h / 2
        root.addSubview(pill)

        // Spinner: Core Animation (runs in the render server).
        let ring = CAShapeLayer()
        ring.frame = CGRect(x: 26, y: (h - 40) / 2, width: 40, height: 40)
        ring.path = CGPath(ellipseIn: CGRect(x: 3, y: 3, width: 34, height: 34), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = NSColor.white.cgColor
        ring.lineWidth = 4
        ring.lineCap = .round
        ring.strokeEnd = 0.7
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0; spin.toValue = -2 * Double.pi; spin.duration = 0.9; spin.repeatCount = .infinity
        ring.add(spin, forKey: "spin")
        pill.layer?.addSublayer(ring)

        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.textColor = .white
        title.frame = NSRect(x: 84, y: 40, width: w - 100, height: 30)
        pill.addSubview(title)
        fpsLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        fpsLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        fpsLabel.frame = NSRect(x: 84, y: 16, width: w - 100, height: 20)
        pill.addSubview(fpsLabel)
    }

    func show() {
        window.orderFrontRegardless()
        if let c = SLSMainConnectionID, let create = SLSSpaceCreate, let lvl = SLSSpaceSetAbsoluteLevel,
           let showS = SLSShowSpaces, let add = SLSSpaceAddWindowsAndRemoveFromSpaces {
            cid = c()
            space = create(cid, 1, 0)
            let r1 = lvl(cid, space, Int32(levelArg))
            let r2 = showS(cid, [space] as CFArray)
            let r3 = add(cid, space, [window.windowNumber] as CFArray, 7)
            say("SkyLight: cid=\(cid) space=\(space) setLevel=\(r1) show=\(r2) addWindow=\(r3) win=\(window.windowNumber)")
        } else {
            say("SkyLight symbols missing: plain window only")
        }
        // App-driven redraw rate: one fps label update per display frame.
        let l = window.contentView!.displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        say("overlay shown (screen locked: \(Self.isLocked()))")
    }

    @objc func frame(_ l: CADisplayLink) {
        frames += 1
        let now = CACurrentMediaTime()
        if now - lastFpsTick >= 1 {
            let fps = Int(Double(frames) / (now - lastFpsTick))
            fpsSamples.append(fps)
            fpsLabel.stringValue = "\(fps) fps · app-driven redraw"
            frames = 0; lastFpsTick = now
            say("fps=\(fps) locked=\(Self.isLocked()) onScreen=\(window.isOnActiveSpace)")
        }
    }

    func setLevel(_ l: Int32) {
        let r = SLSSpaceSetAbsoluteLevel?(cid, space, l) ?? -1
        _ = SLSShowSpaces?(cid, [space] as CFArray)
        title.stringValue = "Level \(l) · Unlocking…"
        say("level -> \(l) (rc=\(r))")
    }

    func hide() {
        link?.invalidate()
        window.orderOut(nil)
        if space != 0 { _ = SLSHideSpaces?(cid, [space] as CFArray); _ = SLSSpaceDestroy?(cid, space) }
        say("overlay hidden; fps samples=\(fpsSamples)")
    }

    static func isLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}

// MARK: - Main
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let args = CommandLine.arguments
var overlay: Overlay?
var levelArg = 100
var assertion: IOPMAssertionID = 0
_ = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                IOPMAssertionLevel(kIOPMAssertionLevelOn), "LockOverlay spike" as CFString, &assertion)
let shotDir = ProcessInfo.processInfo.environment["SHOTS"]

func shot(_ name: String) {
    guard let shotDir else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-t", "jpg", "\(shotDir)/\(name).jpg"]
    try? p.run()
}

/// Cycle through absolute space levels, 4 s each, with a screenshot per level.
func cycleLevels() {
    let levels: [Int32] = [100, 400, 1000, 2000, 10000, 100000, 2147483000]
    let o = Overlay(); overlay = o; o.show()
    for (i, l) in levels.enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 4) { o.setLevel(l) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 4 + 2) { shot("level-\(l)") }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(levels.count) * 4) { o.hide(); say("cycle done"); exit(0) }
}

func showFor(_ secs: Double) {
    let o = Overlay(); overlay = o; o.show()
    DispatchQueue.main.asyncAfter(deadline: .now() + secs) { o.hide(); exit(0) }
}

if let i = args.firstIndex(of: "--now") {
    let secs = (i + 1 < args.count ? Double(args[i + 1]) : nil) ?? 5
    DispatchQueue.main.async { showFor(secs) }
} else {
    say("waiting for the screen to lock…")
    let dnc = DistributedNotificationCenter.default()
    dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
        say("screen locked; showing overlay in 1.5 s")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if args.contains("--cycle") { cycleLevels() } else { showFor(20) }
        }
    }
    dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
        say("screen unlocked")
        overlay?.hide(); exit(0)
    }
}
app.run()
