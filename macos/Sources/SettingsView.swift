import SwiftUI

/// The Settings window (MAC-3, UX.md §5): one pane, no tabs.
///
/// From the top: what state unlocking is in and the one switch that matters,
/// then anything that needs fixing (only while something does), then the watch,
/// then where WatchUnlock shows itself, then the rare, destructive actions.
struct SettingsView: View {
    @Bindable var model: WatchUnlockModel
    var onOpenSetup: () -> Void = {}
    var onClose: () -> Void = {}

    @State private var confirmRemoveWatch = false
    @State private var confirmReset = false
    @State private var editedName = ""
    @FocusState private var isEditingName: Bool

    var body: some View {
        Form {
            statusSection
            if model.isPaired && !issues.isEmpty { issuesSection }
            if model.isPaired {
                watchSection
            }
            appearanceSection
            maintenanceSection
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 460, idealHeight: 600)
        .onAppear {
            model.refreshAll(checkScAuth: true)
            editedName = model.watchDisplayName
        }
        .onChange(of: model.watchDisplayName) { _, newValue in
            if !isEditingName && editedName != newValue { editedName = newValue }
        }
        .onChange(of: isEditingName) { _, focused in
            if !focused { commitName() }
        }
        .confirmationDialog(
            "Remove \(watchName)?",
            isPresented: $confirmRemoveWatch,
            titleVisibility: .visible,
        ) {
            Button("Remove Watch", role: .destructive) {
                if model.removeWatch() {
                    onClose()
                    onOpenSetup()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your watch will stop unlocking this Mac until you pair again.")
        }
        .confirmationDialog(
            "Reset WatchUnlock?",
            isPresented: $confirmReset,
            titleVisibility: .visible,
        ) {
            Button("Reset", role: .destructive) { model.resetApp() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your watch, its login link and WatchUnlock's settings from this Mac. Your password keeps working. Removing the login link needs your password once.")
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            HStack(spacing: WUDesign.Spacing.md) {
                Image(systemName: model.isPaired ? model.menuBarState.sfSymbolName : "lock.open")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(model.isPaired ? statusColor : .secondary)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill((model.isPaired ? statusColor : Color.secondary).opacity(0.15)))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: WUDesign.Spacing.xs / 2) {
                    Text(model.isPaired ? watchName : "No watch paired")
                        .font(.headline)
                    Text(statusLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: WUDesign.Spacing.md)

                if model.isPaired {
                    Toggle("Unlock with Watch", isOn: Binding(
                        get: { model.unlockWithWatchOn },
                        set: { model.setUnlockWithWatch($0) },
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel("Unlock with Watch")
                } else {
                    Button("Set Up Watch…") { onOpenSetup() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(.vertical, WUDesign.Spacing.xs)
            .accessibilityElement(children: .contain)
        } footer: {
            if model.isPaired {
                Text("When your watch is on your wrist, unlocked and nearby, pressing any key on the lock screen unlocks this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusLine: String {
        guard model.isPaired else { return "Pair a watch to unlock this Mac with it." }
        if !model.unlockWithWatchOn { return "Off" }
        var line = model.menuBarState.label
        if case .ready = model.menuBarState, let last = model.agentSnapshot.lastUnlockedAt {
            let date = Date(timeIntervalSince1970: last)
            line += " · Last unlocked " + date.formatted(.relative(presentation: .named))
        }
        return line
    }

    private var statusColor: Color {
        if !model.unlockWithWatchOn { return .secondary }
        switch model.menuBarState {
        case .ready: return .green
        case .notNearby, .paused: return .secondary
        case .needsAttention: return .orange
        }
    }

    // MARK: - Issues (MAC-7)

    private struct Issue: Identifiable {
        let id: String
        let text: String
        let action: String
        let perform: () -> Void
    }

    private var issues: [Issue] {
        var out: [Issue] = []
        if model.needsAccessibilityFix {
            out.append(Issue(id: "ax", text: "WatchUnlock can't type on the lock screen. Turn it on in Accessibility.",
                             action: "Allow Typing…", perform: { model.openAccessibilityAndPrompt() }))
        }
        if model.needsLoginLinkRepair {
            out.append(Issue(id: "link", text: "The login link is missing. Your watch approves once, then macOS asks for your password.",
                             action: "Repair…", perform: { model.repair() }))
        }
        if model.needsCertificates {
            out.append(Issue(id: "certs", text: "This Mac no longer has your watch's certificates. Pair your watch again.",
                             action: "Pair Again…", perform: {
                                 if model.removeWatch(startAtPairStep: true) { onClose(); onOpenSetup() }
                             }))
        }
        if model.needsWatchRePair {
            out.append(Issue(id: "pair", text: "Your watch no longer recognises this Mac.",
                             action: "Pair Again…", perform: {
                                 if model.removeWatch(startAtPairStep: true) { onClose(); onOpenSetup() }
                             }))
        }
        if model.menuBarState.needsAttentionReasons.contains(.watchUnreachableOver24h) {
            out.append(Issue(id: "unreachable", text: "This Mac hasn't reached your watch for over a day. Open WatchUnlock on your watch.",
                             action: "", perform: {}))
        }
        if model.agentRequiresApproval {
            out.append(Issue(id: "login-items", text: "WatchUnlock's background item is turned off in Login Items.",
                             action: "Login Items…", perform: { SystemBridge.openLoginItemsSettings() }))
        }
        return out
    }

    private var issuesSection: some View {
        Section {
            ForEach(issues) { issue in
                HStack(alignment: .firstTextBaseline, spacing: WUDesign.Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(issue.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: WUDesign.Spacing.sm)
                    if !issue.action.isEmpty {
                        Button(issue.action, action: issue.perform)
                    }
                }
            }
            if let msg = model.repairMessage {
                Text(msg).font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("Needs attention")
        }
    }

    // MARK: - Watch

    private var watchSection: some View {
        Section {
            TextField("Name", text: $editedName)
                .focused($isEditingName)
                .onSubmit { commitName() }

            Picker("Range", selection: Binding(
                get: { model.rangeSetting },
                set: { model.setRangeSetting($0) },
            )) {
                ForEach(RangeSetting.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Watch")
        } footer: {
            Text(model.rangeSetting.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Where WatchUnlock shows itself

    private var appearanceSection: some View {
        Section {
            Toggle("Show a message after unlocking", isOn: Binding(
                get: { model.showToastAfterUnlock },
                set: { model.setShowToast($0) },
            ))
            Toggle("Show in menu bar", isOn: Binding(
                get: { model.showInMenuBar },
                set: { model.showInMenuBar = $0 },
            ))
        } footer: {
            if !model.showInMenuBar {
                Text("You can always open these settings by opening WatchUnlock again. The icon comes back by itself when something needs your attention.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Rare actions

    private var maintenanceSection: some View {
        Section {
            if model.isPaired {
                LabeledContent {
                    Button("Repair…") { model.repair() }
                } label: {
                    Text("Repair")
                    Text("Puts the login link back if macOS dropped it.")
                }
                LabeledContent {
                    Button("Remove Watch…") { confirmRemoveWatch = true }
                } label: {
                    Text("Remove Watch")
                    Text("Stops this watch unlocking the Mac. You can pair again.")
                }
                if let err = model.removeWatchError {
                    Text(err).font(.callout).foregroundStyle(.orange)
                }
            }
            LabeledContent {
                Button("Reset WatchUnlock…", role: .destructive) { confirmReset = true }
            } label: {
                Text("Reset WatchUnlock")
                Text("Puts your Mac login back as it was and starts setup over. To uninstall, reset first, then move WatchUnlock to the Trash.")
            }
            if let msg = model.resetMessage {
                Text(msg).font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("Troubleshooting")
        }
    }

    // MARK: - Helpers

    private var watchName: String {
        model.watchDisplayName.isEmpty ? "Watch" : model.watchDisplayName
    }

    private func commitName() {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            editedName = model.watchDisplayName
        } else if trimmed != model.watchDisplayName {
            model.updateWatchName(trimmed)
        }
    }
}
