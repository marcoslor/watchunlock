import SwiftUI
import AppKit
import ServiceManagement

/// WatchUnlock.app (MAC-1, MAC-4, MAC-8, CONV-MAC-01..05); `AppEntry` starts it.
struct WatchUnlockApp: App {
    @NSApplicationDelegateAdaptor(WatchUnlockAppDelegate.self) private var delegate
    private var model: WatchUnlockModel

    init() {
        let args = CommandLine.arguments
        // MAC-12/13: make sure launchd can start the installed agent after an
        // update. `--refresh-agent` forces it (after an install over SSH) and exits.
        let forceRefresh = args.contains("--refresh-agent")
        // MAC-20: card commands run by the agent mid-unlock never restart its job,
        // and a translocated copy never installs one (its path disappears).
        if AgentLaunchPolicy.refreshesAgent(arguments: args),
           !AgentLaunchPolicy.isTranslocated(bundlePath: Bundle.main.bundlePath) {
            Self.refreshAgentRegistrationIfUpdated(force: forceRefresh)
        }
        if forceRefresh { exit(0) }
        // The transient card (UNLOCK-26): the agent runs --card-on right before
        // typing for an approved attempt and --card-off when the attempt ends.
        // Only this app can change its token's configuration. Neither touches
        // the sc_auth pairing. --card-status prints the state and changes nothing.
        if args.contains("--card-off") {
            KeyStore.setDesired(active: false)
            TokenRegistrar.remove()
            print("card: off (registered=\(TokenRegistrar.isRegistered()))")
            exit(0)
        }
        if args.contains("--card-on") {
            KeyStore.setDesired(active: true)
            let ok = SystemBridge.ensureRegisteredFromSavedCerts()
            print("card: on ok=\(ok) (registered=\(TokenRegistrar.isRegistered()))")
            exit(ok ? 0 : 1)
        }
        if args.contains("--card-status") {
            let desired = KeyStore.desiredActive() ? "active" : "inactive"
            print("card: registered=\(TokenRegistrar.isRegistered()) desired=" + desired)
            exit(0)
        }
        if args.contains("--ensure-registered") {
            let ok = SystemBridge.ensureRegisteredFromSavedCerts()
            exit(ok ? 0 : 1)
        }
        if args.contains("--self-test-ctk") {
            let ok = SystemBridge.selfTestCtkRegistration()
            exit(ok ? 0 : 1)
        }
        if args.contains("--ensure-agent-approval") {
            let ok = SystemBridge.ensureAgentApprovalFresh()
            exit(ok ? 0 : 1)
        }
        if args.contains("--reset-local") {
            TokenRegistrar.remove()
            KeyStore.setDesired(active: false)
            SystemBridge.unregisterAgentService()
            SystemBridge.setOpenAtLogin(false)
            WatchSessionKey.delete()
            WatchName.forget()
            SystemBridge.clearLoginKeyHash()
            if let dir = try? KeyStore.storageDirectory() {
                try? FileManager.default.removeItem(at: dir)
            }
            UserDefaults.standard.removePersistentDomain(forName: TokenConstants.macAppBundleID)
            UserDefaults.standard.synchronize()
            exit(0)
        }
        self.model = WatchUnlockModel.shared
    }

    private static func refreshAgentRegistrationIfUpdated(force: Bool) {
        let status = SMAppService.agent(plistName: TokenConstants.agentPlistName).status
        let registered = status == .enabled || status == .requiresApproval
        // MAC-13: no Team ID → plain user LaunchAgent (also moves an old SMAppService install over).
        if AgentLaunchPolicy.method(teamID: AgentLaunchPolicy.teamID(of: Bundle.main.bundleURL)) == .userLaunchAgent {
            let installed = FileManager.default.fileExists(atPath: AgentLaunchPolicy.userLaunchAgentURL().path)
            if force || registered || installed { SystemBridge.installUserLaunchAgent() }
            return
        }
        let agent = Bundle.main.bundleURL // MAC-21: the agent is this app's executable
        guard let dir = try? KeyStore.storageDirectory() else { return }
        let current = AgentRegistrationRecord.codeHash(of: agent)
        let recorded = AgentRegistrationRecord.recorded(in: dir)
        guard force || AgentRegistrationRecord.needsRefresh(registered: registered, recorded: recorded, current: current),
              let current else { return }
        SystemBridge.unregisterAgentService()
        SystemBridge.registerAgentService()
        AgentRegistrationRecord.record(current, in: dir)
    }

    var body: some Scene {
        MenuBarExtra(isInserted: Binding(
            get: { model.menuBarVisible },
            // MAC-22: only a person removing the item while ready is a choice; the
            // item going away because setup started must not turn the setting off.
            set: { model.menuBarItemInsertionChanged($0) },
        )) {
            Text(model.menuBarStatusLine)
            Toggle("Unlock with Watch", isOn: Binding(
                get: { model.unlockWithWatchOn },
                set: { model.setUnlockWithWatch($0) },
            ))
            if model.needsAccessibilityFix {
                Button("Allow Typing…") {
                    model.openAccessibilityAndPrompt()
                }
            }
            if model.needsLoginLinkRepair {
                Button("Repair Login Link…") {
                    model.repair()
                }
            }
            if model.needsWatchRePair {
                Button("Pair Watch Again…") {
                    if model.removeWatch(startAtPairStep: true) {
                        delegate.openAppropriateWindow()
                    }
                }
            }
            if model.agentRequiresApproval {
                Button("Allow in Login Items…") {
                    SystemBridge.openLoginItemsSettings()
                }
            }
            Divider()
            Button("Settings…") {
                delegate.openAppropriateWindow()
            }
            .keyboardShortcut(",", modifiers: .command)
            Button("Quit WatchUnlock") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        } label: {
            Image(systemName: model.menuBarState.sfSymbolName)
                .accessibilityLabel("WatchUnlock: \(model.menuBarState.label)")
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                // MAC-22: no Settings while setting up; setup is the only window.
                if model.surfaces.settingsAvailable {
                    Button("Settings…") {
                        delegate.openAppropriateWindow()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
            }
            CommandGroup(after: .saveItem) {
                Button("Close") {
                    NSApp.keyWindow?.performClose(nil)
                }
                .keyboardShortcut("w", modifiers: .command)
            }
        }

        // Keeps SwiftUI's App scene graph alive when MenuBarExtra(isInserted: false)
        // is hidden by default (MAC-1, MAC-8), so applicationDidFinishLaunching and
        // Spotlight/Finder reopen always present Setup or Settings.
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class WatchUnlockAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var setupWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var didInitialOpen = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination("WatchUnlock background menu bar and toast host")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // LSUIElement app: never quit when windows close (CONV-MAC-05).
        didInitialOpen = true
        // MAC-22: Remove Watch and Reset go back to setting up; setup replaces Settings.
        WatchUnlockModel.shared.onModeChange = { [weak self] mode in
            self?.modeChanged(to: mode)
        }
        // MAC-21: LaunchServices may hand "open WatchUnlock" to the agent, which
        // shares this bundle; the agent then asks this process to show its window.
        DistributedNotificationCenter.default().addObserver(
            forName: TokenConstants.showWindowNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.openAppropriateWindow() }
        }
        openAppropriateWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in // gcd: ensure activation after SwiftUI scene bootstrap
            guard let self else { return }
            if self.setupWindow?.isVisible != true && self.settingsWindow?.isVisible != true {
                self.openAppropriateWindow()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openAppropriateWindow()
        return true
    }

    private func modeChanged(to mode: AppMode) {
        switch mode {
        case .settingUp:
            settingsWindow?.close()
            showSetupWindow(model: WatchUnlockModel.shared)
        case .ready:
            break // the menu bar item appears by itself; You're set stays until Done
        }
    }

    func openAppropriateWindow() {
        let model = WatchUnlockModel.shared
        model.refreshAll(checkScAuth: true)
        model.reconcileStartupAndSetupState()
        if model.shouldShowSetupOnLaunch {
            showSetupWindow(model: model)
        } else {
            showSettingsWindow(model: model)
        }
    }

    private func showSetupWindow(model: WatchUnlockModel) {
        NSApp.setActivationPolicy(.regular)
        if let existing = setupWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let view = SetupWindowView(model: model) { [weak self] in
            self?.setupWindow?.close()
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Set Up WatchUnlock"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(SetupFlowView.windowSize)
        window.center()
        setupWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func showSettingsWindow(model: WatchUnlockModel) {
        NSApp.setActivationPolicy(.regular)
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let view = SettingsView(
            model: model,
            onOpenSetup: { [weak self] in
                self?.showSetupWindow(model: WatchUnlockModel.shared)
            },
            onClose: { [weak self] in
                self?.settingsWindow?.close()
            },
        )
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "WatchUnlock"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 520, height: 600))
        window.contentMinSize = NSSize(width: 520, height: 460)
        window.contentMaxSize = NSSize(width: 520, height: 2000)
        window.center()
        settingsWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === setupWindow {
            let model = WatchUnlockModel.shared
            model.pairingController.cancelPairing()
            model.pairingController.sendCalibration(.windowClosed)
            // MAC-22: while setting up, the setup window is all there is of the
            // app, so closing it quits; opening WatchUnlock again resumes setup.
            if model.surfaces.closingSetupWindowQuits {
                DispatchQueue.main.async { NSApp.terminate(nil) } // gcd: after the window finishes closing
                return
            }
        }
        let anyVisible = (setupWindow?.isVisible == true && closed !== setupWindow) ||
            (settingsWindow?.isVisible == true && closed !== settingsWindow)
        if !anyVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
