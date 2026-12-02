import AppKit
import SwiftUI

/// Non-activating glass capsule toast shown after a watch unlock
/// (UNLOCK-7, UNLOCK-9, UNLOCK-10, UNLOCK-11, docs/DESIGN.md §1).
@MainActor
final class UnlockToastController {
    static let shared = UnlockToastController()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(watchName: String) {
        guard AgentStateStore.isShowToastEnabled() else { return }

        dismissTask?.cancel()
        panel?.orderOut(nil)
        panel = nil

        let displayWatch = watchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = "Your \(displayWatch.isEmpty ? "Watch" : displayWatch) unlocked this Mac"

        let content = ToastContentView(sentence: sentence)
        let hosting = NSHostingView(rootView: content)
        let fitting = hosting.fittingSize
        let width = min(max(fitting.width, 160), 420)
        let height: CGFloat = 36

        let container: NSView
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            box.layer?.cornerRadius = height / 2
            box.layer?.masksToBounds = true
            hosting.frame = box.bounds
            hosting.autoresizingMask = [.width, .height]
            box.addSubview(hosting)
            container = box
        } else if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            glass.style = .regular
            glass.cornerRadius = height / 2
            hosting.frame = glass.bounds
            hosting.autoresizingMask = [.width, .height]
            glass.contentView = hosting
            container = glass
        } else {
            let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            effect.material = .hudWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = height / 2
            effect.layer?.masksToBounds = true
            hosting.frame = effect.bounds
            hosting.autoresizingMask = [.width, .height]
            effect.addSubview(hosting)
            container = effect
        }

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newPanel.ignoresMouseEvents = true
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.contentView = container

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let x = screen.frame.midX - width / 2
            let y = screen.visibleFrame.maxY - height - 8
            newPanel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        }

        newPanel.alphaValue = 0
        newPanel.orderFrontRegardless()
        self.panel = newPanel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            newPanel.animator().alphaValue = 1
        }

        // UNLOCK-10: VoiceOver announces the sentence once when the toast appears.
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: sentence,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ],
        )

        dismissTask = Task { @MainActor [weak self, weak newPanel] in
            // 0.2 s fade-in + 2.5 s hold = 2.7 s before fade-out.
            try? await Task.sleep(for: .milliseconds(2700))
            guard !Task.isCancelled, let newPanel else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                newPanel.animator().alphaValue = 0
            } completionHandler: { [weak self, weak newPanel] in
                Task { @MainActor in
                    newPanel?.orderOut(nil)
                    if self?.panel === newPanel {
                        self?.panel = nil
                    }
                }
            }
        }
    }
}

private struct ToastContentView: View {
    let sentence: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.open.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.callout.weight(.medium))
            Text(sentence)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(sentence)
    }
}
