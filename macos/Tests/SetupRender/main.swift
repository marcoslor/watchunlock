import SwiftUI
import AppKit

// Draws every setup step offscreen to PNG, light and dark (MAC-19), from fake
// `SetupFlowState` values. It never touches the model, the keychain, Bluetooth,
// the card or the installed app: it links only the pure view and machines.

struct Scene {
    let name: String
    let state: SetupFlowState
}

let scenes: [Scene] = [
    Scene(name: "1-welcome", state: .init(step: .welcome)),
    Scene(name: "1b-welcome-after-reset", state: .init(
        step: .welcome,
        resetNotice: "WatchUnlock was reset. To uninstall it, move it to the Trash, and remove WatchUnlock from your watch.")),
    Scene(name: "2-watch-app", state: .init(step: .watchApp, canGoBack: true)),
    Scene(name: "3a-pair-looking", state: .init(step: .pair, canGoBack: true, pairing: .lookingForWatch)),
    Scene(name: "3b-pair-code", state: .init(step: .pair, canGoBack: true,
                                             pairing: .codeShown(code: "482913", watchName: "Galaxy Watch8 Classic"))),
    Scene(name: "3c-pair-failed", state: .init(step: .pair, canGoBack: true, pairing: .failed)),
    Scene(name: "3d-pair-bluetooth-denied", state: .init(step: .pair, canGoBack: true, pairing: .bluetoothDenied)),
    Scene(name: "3e-pair-declined", state: .init(step: .pair, canGoBack: true, pairing: .declined)),
    Scene(name: "4a-login-link", state: .init(step: .loginLink, canRemoveWatch: true)),
    Scene(name: "4b-login-link-looking", state: .init(step: .loginLink, canRemoveWatch: true,
                                                      loginLinkProgress: "Looking for your watch… Keep WatchUnlock open on it, near your Mac.",
                                                      loginLinkBusy: true)),
    Scene(name: "4b2-login-link-approve", state: .init(step: .loginLink, canRemoveWatch: true,
                                                       loginLinkProgress: "Approve on your watch.",
                                                       loginLinkBusy: true)),
    Scene(name: "4c-login-link-cancelled", state: .init(step: .loginLink, canRemoveWatch: true,
                                                        loginLinkError: "WatchUnlock can't unlock your Mac without this step.",
                                                        loginLinkButtonTitle: "Try Again")),
    Scene(name: "5a-typing", state: .init(step: .typing, canRemoveWatch: true)),
    Scene(name: "5b-typing-login-items", state: .init(step: .typing, canRemoveWatch: true, agentRequiresApproval: true)),
    Scene(name: "6a-try-it", state: .init(step: .tryIt, canRemoveWatch: true)),
    Scene(name: "6b-try-it-hint", state: .init(step: .tryIt, canRemoveWatch: true,
                                               tryItHint: "Last try was skipped because your watch was locked. Unlock your watch and try again.")),
    Scene(name: "7-done", state: .init(step: .done)),
    Scene(name: "0-translocated", state: .init(step: .welcome, translocated: true)),
]

@MainActor
func render(_ scene: Scene, dark: Bool, into dir: URL) throws {
    let size = SetupFlowView.windowSize
    // The window server draws Liquid Glass, and an offscreen capture never
    // reaches it, so buttons draw with their bordered stand-ins here.
    let host = NSHostingView(rootView: SetupFlowView(state: scene.state)
        .environment(\.wuOffscreenRender, true)
        .environment(\.controlActiveState, .key))
    let window = NSWindow(
        contentRect: CGRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
        styleMask: [.titled, .closable, .miniaturizable],
        backing: .buffered,
        defer: false,
    )
    window.title = "Set Up WatchUnlock"
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    window.setContentSize(size)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))

    let frameView = window.contentView?.superview ?? host
    guard let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return }
    frameView.cacheDisplay(in: frameView.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    let url = dir.appendingPathComponent("setup-\(scene.name)-\(dark ? "dark" : "light").png")
    try png.write(to: url)
    print(url.path)
    window.close()
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.temporaryDirectory.path)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
MainActor.assumeIsolated {
    do {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for scene in scenes {
            for dark in [false, true] {
                try render(scene, dark: dark, into: outDir)
            }
        }
    } catch {
        print("render-setup: failed, code \((error as NSError).code)")
        exit(1)
    }
}
