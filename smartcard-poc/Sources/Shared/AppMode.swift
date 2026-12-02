import Foundation

/// MAC-22: WatchUnlock is either setting up or ready, and every surface (the menu
/// bar item, Settings, the window that opens, what closing it does, open at
/// login) follows from that one value, so they can't disagree. The mode is a
/// projection of `SetupStepMachine`: ready from You're set on, with a watch paired.
enum AppMode: Equatable, CustomStringConvertible {
    /// Until Try it succeeds or is skipped: only the setup window.
    case settingUp
    /// You're set: the menu bar companion and Settings.
    case ready

    init(setupStep: SetupStepMachine.Step, isPaired: Bool) {
        self = setupStep == .done && isPaired ? .ready : .settingUp
    }

    var description: String {
        switch self {
        case .settingUp: return "settingUp"
        case .ready: return "ready"
        }
    }

    enum Window: Equatable {
        case setup
        case settings
    }

    struct Surfaces: Equatable {
        /// The menu bar item is in the menu bar.
        var menuBarItem: Bool
        /// Settings… (app menu, ⌘, and the menu bar item) can be opened.
        var settingsAvailable: Bool
        /// The window opening WatchUnlock shows.
        var windowOnOpen: Window
        /// Closing the setup window quits the app: nothing else of it is visible.
        var closingSetupWindowQuits: Bool
        /// The app is a login item (MAC-15).
        var opensAtLogin: Bool
    }

    /// The Show in menu bar setting after SwiftUI reports the item inserted or
    /// removed. Only a change the person made counts: while ready, and not one
    /// that attention (MAC-7) or setup (which hides the item) caused.
    static func menuBarPreference(after inserted: Bool, mode: AppMode, current: Bool, needsAttention: Bool) -> Bool {
        guard mode == .ready, !needsAttention else { return current }
        return inserted
    }

    /// - Parameters:
    ///   - menuBarPreferred: the person's Show in menu bar setting (on by default).
    ///   - needsAttention: something in MAC-7 needs fixing.
    func surfaces(menuBarPreferred: Bool, needsAttention: Bool) -> Surfaces {
        switch self {
        case .settingUp:
            return Surfaces(menuBarItem: false, settingsAvailable: false, windowOnOpen: .setup,
                            closingSetupWindowQuits: true, opensAtLogin: false)
        case .ready:
            return Surfaces(menuBarItem: menuBarPreferred || needsAttention, settingsAvailable: true,
                            windowOnOpen: .settings, closingSetupWindowQuits: false, opensAtLogin: true)
        }
    }
}
