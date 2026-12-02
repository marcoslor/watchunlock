import SwiftUI
import AppKit

/// What the setup window shows, as plain values, so the view needs no model,
/// keychain or Bluetooth to draw (MAC-19). `SetupWindowView` fills it from
/// `WatchUnlockModel`; `macos/Tests/render-setup.sh` fills it with fakes.
struct SetupFlowState: Equatable {
    var step: SetupStepMachine.Step
    var canGoBack: Bool = false
    /// Once Pair succeeded, the leading button is Remove Watch… instead of Back.
    var canRemoveWatch: Bool = false
    var pairing: MacPairingMachine.State = .idle
    var loginLinkProgress: String?
    var loginLinkError: String?
    var loginLinkBusy: Bool = false
    var loginLinkButtonTitle: String = "Link to Login"
    var agentRequiresApproval: Bool = false
    var tryItHint: String?
    /// MAC-6, MAC-22: after Reset, Welcome says how to finish uninstalling.
    var resetNotice: String?
    /// MAC-20: macOS runs this copy from AppTranslocation; setup can't work here.
    var translocated: Bool = false
}

/// What the setup window's buttons do. Each defaults to nothing.
struct SetupFlowActions {
    var advance: () -> Void = {}
    var back: () -> Void = {}
    var removeWatch: () -> Void = {}
    var copyDownloadLink: () -> Void = {}
    var retryPairing: () -> Void = {}
    var openBluetoothSettings: () -> Void = {}
    var linkToLogin: () -> Void = {}
    var openLoginItems: () -> Void = {}
    var openAccessibility: () -> Void = {}
    var tryItAppeared: () -> Void = {}
    var skipTryIt: () -> Void = {}
    var finish: () -> Void = {}
    var quit: () -> Void = {}
}

/// The setup window, one step at a time like Apple's setup assistants
/// (MAC-19, UX.md §5): "Step N of 6" at the top, the step's symbol, title and
/// one line, what the step needs, then Back at the leading edge and the step's
/// primary action at the trailing edge.
struct SetupFlowView: View {
    static let watchAppDownloadURL = "https://github.com/marcoslor/watchunlock/releases/latest"
    static let windowSize = CGSize(width: 620, height: 548)

    let state: SetupFlowState
    var actions = SetupFlowActions()

    @State private var copiedLink = false
    @State private var doneBounce = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var step: SetupStepMachine.Step { state.step }

    var body: some View {
        VStack(spacing: 0) {
            SetupStepIndicator(step: step)
                .padding(.top, WUDesign.Spacing.lg)
                .padding(.bottom, WUDesign.Spacing.sm)
                .opacity(state.translocated ? 0 : 1)
            ScrollView {
                VStack(spacing: WUDesign.Spacing.xl) {
                    if state.translocated {
                        translocatedContent
                    } else {
                        header
                        stepContent
                            .frame(maxWidth: 500)
                    }
                }
                .padding(.horizontal, WUDesign.Spacing.xxl)
                .padding(.top, WUDesign.Spacing.lg)
                .padding(.bottom, WUDesign.Spacing.xl)
                .frame(maxWidth: .infinity)
                .id(step)
                .transition(.opacity)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer
                .padding(.horizontal, WUDesign.Spacing.xl)
                .padding(.vertical, WUDesign.Spacing.lg)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: step)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
    }

    // MARK: - MAC-20: running from a temporary copy

    static let translocatedHeading = "Move WatchUnlock to Applications"
    static let translocatedSummary = "macOS is running WatchUnlock from a temporary copy, so it can't add your watch to your login from here."

    private var translocatedContent: some View {
        VStack(spacing: WUDesign.Spacing.xl) {
            VStack(spacing: WUDesign.Spacing.md) {
                hero("folder.fill.badge.plus", tint: .accentColor)
                    .frame(height: 64)
                    .accessibilityHidden(true)
                Text(Self.translocatedHeading)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.translocatedSummary)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)
            }
            SetupSection {
                SetupRow(symbol: "1.circle.fill", title: "Quit WatchUnlock.")
                SetupRow(symbol: "2.circle.fill", title: "In Finder, drag WatchUnlock into the Applications folder.",
                         detail: "If it's already there, drag it to the Desktop and back.")
                SetupRow(symbol: "3.circle.fill", title: "Open WatchUnlock from Applications.")
            }
            .frame(maxWidth: 500)
        }
    }

    // MARK: - Header: symbol, title, one line

    private var header: some View {
        VStack(spacing: WUDesign.Spacing.md) {
            heroSymbol
                .frame(height: 64)
                .accessibilityHidden(true)
            Text(step.heading)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(step.summary)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
        }
    }

    @ViewBuilder
    private var heroSymbol: some View {
        switch step {
        case .welcome:
            // One picture: touch the Mac, the watch approves, the Mac unlocks (UX.md §5).
            HStack(spacing: WUDesign.Spacing.lg) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(.primary)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.tint)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                Image(systemName: "lock.open.fill")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(.green)
            }
            .symbolRenderingMode(.hierarchical)
        case .pair:
            if case .paired = state.pairing {
                hero("checkmark.circle.fill", tint: .green)
            } else if isPairingProblem {
                hero("exclamationmark.triangle.fill", tint: .orange, rendering: .multicolor)
            } else {
                hero("dot.radiowaves.left.and.right", tint: .accentColor)
                    .symbolEffect(.variableColor.iterative, options: .repeating,
                                  isActive: !reduceMotion && state.pairing != .idle && !isCodeShown)
            }
        case .done:
            hero("checkmark.circle.fill", tint: .green)
                .symbolEffect(.bounce, value: doneBounce)
                .onAppear { if !reduceMotion { doneBounce += 1 } }
        default:
            hero(Self.symbol(for: step), tint: .accentColor)
        }
    }

    private func hero(_ name: String, tint: Color, rendering: SymbolRenderingMode = .hierarchical) -> some View {
        Image(systemName: name)
            .font(.system(size: 56, weight: .regular))
            .symbolRenderingMode(rendering)
            .foregroundStyle(tint)
    }

    static func symbol(for step: SetupStepMachine.Step) -> String {
        switch step {
        case .welcome: return "lock.open.fill"
        case .watchApp: return "arrow.down.circle.fill"
        case .pair: return "dot.radiowaves.left.and.right"
        case .loginLink: return "person.badge.key.fill"
        case .typing: return "keyboard"
        case .tryIt: return "lock.laptopcomputer"
        case .done: return "checkmark.circle.fill"
        }
    }

    // MARK: - Step content

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome: welcomeContent
        case .watchApp: watchAppContent
        case .pair: pairContent
        case .loginLink: loginLinkContent
        case .typing: typingContent
        case .tryIt: tryItContent
        case .done: doneContent
        }
    }

    private var welcomeContent: some View {
        VStack(spacing: WUDesign.Spacing.md) {
            if let notice = state.resetNotice {
                SetupNotice(text: notice, isProblem: false)
            }
            SetupSection {
                SetupRow(symbol: "person.2.fill",
                         title: "Anyone who touches your Mac while you're nearby, wearing your unlocked watch, can unlock it.")
                SetupRow(symbol: "arrow.clockwise",
                         title: "After a restart, use your password once.")
            }
        }
    }

    private var watchAppContent: some View {
        // A watch can't install an app from a browser download. Today the watch
        // app goes on from a computer with adb (README.md, docs/INSTALL.md).
        HStack(alignment: .top, spacing: WUDesign.Spacing.lg) {
            SetupSection {
                if let qr = WUDesign.qrCodeImage(for: Self.watchAppDownloadURL) {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 132, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: WUDesign.Radius.inner, style: .continuous))
                        .padding(.vertical, WUDesign.Spacing.xs)
                        .accessibilityLabel("QR code for the WatchUnlock download page")
                }
            }
            .fixedSize()
            SetupSection {
                SetupRow(symbol: "1.circle.fill", title: "On a computer, download the watch app from this link.")
                SetupRow(symbol: "2.circle.fill", title: "Turn on ADB debugging on your watch.")
                SetupRow(symbol: "3.circle.fill", title: "Install the app with adb, as the install guide describes.")
                SetupRow(symbol: "4.circle.fill", title: "Open WatchUnlock on your watch and allow Nearby devices.")
            }
        }
    }

    @ViewBuilder
    private var pairContent: some View {
        switch state.pairing {
        case .codeShown(let code, let watchName):
            SetupSection {
                VStack(spacing: WUDesign.Spacing.sm) {
                    Text("Found \(watchName)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("\(code.prefix(3)) \(code.suffix(3))")
                        .font(.system(size: 48, weight: .semibold).monospacedDigit())
                        .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                    Text("Tap ✓ on your watch if it shows the same code.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, WUDesign.Spacing.md)
            }
        case .paired(let watchName):
            SetupSection {
                SetupRow(symbol: "checkmark.circle.fill", tint: .green, rendering: .monochrome,
                         title: "Paired with \(watchName)")
            }
        case .bluetoothDenied:
            SetupSection {
                SetupRow(symbol: "exclamationmark.triangle.fill", tint: .orange, rendering: .monochrome,
                         title: "WatchUnlock needs Bluetooth to talk to your watch",
                         detail: "Turn on WatchUnlock in System Settings → Privacy & Security → Bluetooth, then click Try Again.")
            }
        case .declined:
            SetupSection {
                SetupRow(symbol: "xmark.circle.fill", tint: .orange, rendering: .monochrome,
                         title: "Pairing was declined on your watch.",
                         detail: "Tap Pair a Mac on your watch, then click Try Again.")
            }
        case .timedOut:
            SetupSection {
                SetupRow(symbol: "clock.badge.exclamationmark.fill", tint: .orange, rendering: .monochrome,
                         title: "Nobody confirmed in time. Try again.",
                         detail: "Open WatchUnlock on your watch, tap Pair a Mac, then click Try Again.")
            }
        case .failed:
            SetupSection {
                SetupRow(symbol: "exclamationmark.triangle.fill", tint: .orange, rendering: .monochrome,
                         title: "Could not connect to your watch. Make sure Pair a Mac is open, then try again.",
                         detail: "Keep your watch unlocked and near your Mac.")
                alreadyListedRow
            }
        case .idle, .lookingForWatch:
            SetupSection {
                SetupProgressRow(title: "Looking for your watch…")
                alreadyListedRow
            }
        }
    }

    private var alreadyListedRow: some View {
        SetupRow(symbol: "info.circle", tint: .secondary,
                 title: "Already paired before?",
                 detail: "If this Mac is listed on your watch, tap its name, then Pair a different Mac.")
    }

    private var loginLinkContent: some View {
        VStack(spacing: WUDesign.Spacing.md) {
            SetupSection {
                SetupRow(symbol: "hand.raised.fill",
                         title: "Keep your watch on your wrist and unlocked",
                         detail: "It approves this step once.")
                SetupRow(symbol: "key.fill",
                         title: "The private keys stay on your watch",
                         detail: "Linking adds one smart-card entry to your login. Reset WatchUnlock removes it.")
                if let progress = state.loginLinkProgress {
                    SetupProgressRow(title: progress)
                }
            }
            if let error = state.loginLinkError {
                SetupNotice(text: error)
            }
        }
    }

    private var typingContent: some View {
        VStack(spacing: WUDesign.Spacing.md) {
            SetupSection {
                SetupRow(symbol: "1.circle.fill",
                         title: "Click Open System Settings.",
                         detail: "WatchUnlock adds itself to the Accessibility list for you.")
                SetupRow(symbol: "2.circle.fill",
                         title: "Turn on WatchUnlock.",
                         detail: "It needs this to type on the lock screen. This step continues by itself. If WatchUnlock is already on and nothing happens, select it, click −, then click Open System Settings again.")
                if !state.agentRequiresApproval {
                    SetupProgressRow(title: "Waiting for Accessibility access…")
                }
            }
            if state.agentRequiresApproval {
                SetupNotice(text: "WatchUnlock is turned off in Login Items. Allow it in System Settings → General → Login Items first.")
            }
        }
    }

    private var tryItContent: some View {
        VStack(spacing: WUDesign.Spacing.md) {
            SetupSection {
                SetupProgressRow(title: "Waiting for an unlock from your watch…")
                SetupRow(symbol: "hand.tap.fill",
                         title: "Wear your unlocked watch near the keyboard",
                         detail: "Your wrist feels two quick beats as your Mac unlocks.")
            }
            if let hint = state.tryItHint {
                SetupNotice(text: hint)
            }
        }
        .onAppear { actions.tryItAppeared() }
    }

    /// MAC-22: the menu bar item appears as this step does.
    private var doneContent: some View {
        SetupSection {
            SetupRow(symbol: "menubar.arrow.up.rectangle",
                     title: "WatchUnlock is in the menu bar.",
                     detail: "Use it to turn unlocking off for a while, or to open Settings. You can hide it in Settings.")
        }
    }

    // MARK: - Footer: Back leading, primary trailing (CONV-MAC-02)

    private var footer: some View {
        GlassEffectContainer(spacing: WUDesign.Spacing.md) {
            HStack(spacing: WUDesign.Spacing.md) {
                if state.translocated {
                    EmptyView()
                } else if state.canGoBack {
                    Button("Back", action: actions.back)
                        .wuSecondaryButton()
                } else if state.canRemoveWatch {
                    Button("Remove Watch…", action: actions.removeWatch)
                        .wuSecondaryButton()
                        .disabled(state.loginLinkBusy)
                }
                Spacer(minLength: WUDesign.Spacing.md)
                trailingButtons
            }
        }
    }

    @ViewBuilder
    private var trailingButtons: some View {
        if state.translocated {
            primary("Quit WatchUnlock", action: actions.quit)
        } else {
            stepTrailingButtons
        }
    }

    @ViewBuilder
    private var stepTrailingButtons: some View {
        switch step {
        case .welcome:
            primary("Continue", action: actions.advance)
        case .watchApp:
            Button {
                actions.copyDownloadLink()
                copiedLink = true
            } label: {
                Label(copiedLink ? "Copied" : "Copy Download Link",
                      systemImage: copiedLink ? "checkmark" : "link")
                    .contentTransition(.symbolEffect(.replace))
            }
            .wuSecondaryButton()
            primary("Continue", action: actions.advance)
        case .pair:
            switch state.pairing {
            case .bluetoothDenied:
                Button("Open System Settings", action: actions.openBluetoothSettings)
                    .wuSecondaryButton()
                primary("Try Again", action: actions.retryPairing)
            case .declined, .timedOut, .failed:
                primary("Try Again", action: actions.retryPairing)
            default:
                EmptyView()
            }
        case .loginLink:
            primary(state.loginLinkButtonTitle, action: actions.linkToLogin)
                .disabled(state.loginLinkBusy)
        case .typing:
            if state.agentRequiresApproval {
                Button("Open Login Items", action: actions.openLoginItems)
                    .wuSecondaryButton()
            }
            primary("Open System Settings", action: actions.openAccessibility)
        case .tryIt:
            Button("Skip", action: actions.skipTryIt)
                .wuSecondaryButton()
        case .done:
            primary("Done", action: actions.finish)
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .wuPrimaryButton()
            .keyboardShortcut(.defaultAction)
    }

    private var isCodeShown: Bool {
        if case .codeShown = state.pairing { return true }
        return false
    }

    private var isPairingProblem: Bool {
        switch state.pairing {
        case .bluetoothDenied, .declined, .timedOut, .failed: return true
        default: return false
        }
    }
}

// MARK: - Step indicator

/// "Step 3 of 6" over six dots; the current step's dot is a wider capsule
/// (MAC-19). You're set shows the dots full and no label.
struct SetupStepIndicator: View {
    let step: SetupStepMachine.Step
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: WUDesign.Spacing.sm) {
            Text(step.progressLabel ?? "Setup complete")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            HStack(spacing: WUDesign.Spacing.xs + 2) {
                ForEach(1 ... SetupStepMachine.Step.numberedCount, id: \.self) { n in
                    Capsule()
                        .fill(fill(for: n))
                        .frame(width: n == step.number ? 22 : 7, height: 7)
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: step)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.progressLabel.map { "\($0): \(step.title)" } ?? "Setup complete")
    }

    private func fill(for n: Int) -> AnyShapeStyle {
        guard let current = step.number else { return AnyShapeStyle(.tint) }
        if n == current { return AnyShapeStyle(.tint) }
        if n < current { return AnyShapeStyle(.tint.opacity(0.45)) }
        return AnyShapeStyle(.quaternary)
    }
}

// MARK: - Building blocks

/// A grouped section like a System Settings form group: rows on the
/// grouped-content fill, separated by inset dividers.
struct SetupSection<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { offset, row in
                    if offset > 0 {
                        Divider().padding(.leading, WUDesign.Spacing.md)
                    }
                    row
                        .padding(.horizontal, WUDesign.Spacing.md)
                        .padding(.vertical, WUDesign.Spacing.sm)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: WUDesign.Radius.section, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: WUDesign.Radius.section, style: .continuous)
                .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
        }
    }
}

/// One row: a symbol, a line and an optional helper line.
struct SetupRow: View {
    let symbol: String
    var tint: Color = .accentColor
    var rendering: SymbolRenderingMode = .hierarchical
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WUDesign.Spacing.md) {
            Image(systemName: symbol)
                .symbolRenderingMode(rendering)
                .foregroundStyle(tint)
                .font(.title3)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WUDesign.Spacing.xs / 2) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A row that waits: a small spinner and what it waits for.
struct SetupProgressRow: View {
    let title: String

    var body: some View {
        HStack(spacing: WUDesign.Spacing.md) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 24)
            Text(title)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A problem on this step, in orange, under its section.
struct SetupNotice: View {
    let text: String
    /// A problem (orange triangle) or plain information (blue i).
    var isProblem: Bool = true

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isProblem ? Color.orange : Color.accentColor)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, WUDesign.Spacing.xs)
    }
}
