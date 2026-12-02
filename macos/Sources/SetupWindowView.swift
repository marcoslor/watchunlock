import SwiftUI
import AppKit

/// Guided first-run setup window (MAC-4, MAC-5, MAC-9, MAC-19, PAIR-1..10,
/// RANGE-1..2, UX.md §5). It feeds `SetupFlowView` from `WatchUnlockModel` and
/// runs what its buttons ask for; the look lives in `SetupFlowView`.
struct SetupWindowView: View {
    @Bindable var model: WatchUnlockModel
    var onClose: () -> Void = {}

    @State private var confirmRemoveWatchMidSetup = false

    var body: some View {
        SetupFlowView(state: flowState, actions: flowActions)
            .onAppear {
                model.reconcileStartupAndSetupState()
                model.pairingController.sendCalibration(.stepChanged(model.setupMachine.step, isPaired: model.isPaired))
                if model.setupMachine.step == .pair && model.pairingController.machine.state == .idle {
                    startPairStep()
                }
            }
            .onDisappear {
                model.pairingController.cancelPairing()
                model.pairingController.sendCalibration(.windowClosed)
            }
            .confirmationDialog(
                "Remove \(model.watchDisplayName.isEmpty ? "Watch" : model.watchDisplayName)?",
                isPresented: $confirmRemoveWatchMidSetup,
                titleVisibility: .visible,
            ) {
                Button("Remove Watch", role: .destructive) {
                    if model.removeWatch(startAtPairStep: true) {
                        startPairStep()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Forgets this watch on your Mac and returns to Pair so you can pair again.")
            }
    }

    private var flowState: SetupFlowState {
        let machine = model.setupMachine
        return SetupFlowState(
            step: machine.step,
            canGoBack: machine.canGoBack,
            canRemoveWatch: machine.pairCompleted && machine.step != .done,
            pairing: model.pairingController.machine.state,
            loginLinkProgress: model.loginLinkProgress,
            loginLinkError: model.loginLinkError,
            loginLinkBusy: model.loginLinkBusy,
            loginLinkButtonTitle: model.loginLinkButtonTitle,
            agentRequiresApproval: model.agentRequiresApproval,
            tryItHint: model.tryItRefusalHint,
            showInMenuBar: model.showInMenuBar,
            translocated: AgentLaunchPolicy.isTranslocated(bundlePath: Bundle.main.bundlePath),
        )
    }

    private var flowActions: SetupFlowActions {
        SetupFlowActions(
            advance: {
                let wasWatchApp = model.setupMachine.step == .watchApp
                model.advanceSetup(.advance)
                if wasWatchApp { startPairStep() }
            },
            back: {
                model.pairingController.cancelPairing()
                model.advanceSetup(.back)
            },
            removeWatch: { confirmRemoveWatchMidSetup = true },
            copyDownloadLink: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(SetupFlowView.watchAppDownloadURL, forType: .string)
            },
            retryPairing: { startPairStep() },
            openBluetoothSettings: { SystemBridge.openBluetoothSettings() },
            linkToLogin: { model.runLoginLinkStep() },
            openLoginItems: { SystemBridge.openLoginItemsSettings() },
            openAccessibility: { model.openAccessibilityAndPrompt() },
            tryItAppeared: { model.enableTypingForTryIt() },
            skipTryIt: { model.advanceSetup(.skipTryIt) },
            setShowInMenuBar: { model.showInMenuBar = $0 },
            finish: {
                model.pairingController.sendCalibration(.windowClosed)
                onClose()
            },
            quit: { NSApp.terminate(nil) },
        )
    }

    private func startPairStep() {
        let macName = Host.current().localizedName ?? "Mac"
        model.pairingController.startPairing(
            macName: macName,
            onCodeShown: {
                NSApp.activate(ignoringOtherApps: true)
            },
            onPaired: { _ in
                model.advanceSetup(.pairSucceeded)
                NSApp.activate(ignoringOtherApps: true)
            },
        )
    }
}
