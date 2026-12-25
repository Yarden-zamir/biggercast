import SwiftUI

/// Every shortcut of one action: how each is pressed and in which apps it works.
struct ShortcutTriggersPanel: View {
    let action: HotKeyAction

    @Environment(HotKeyManager.self) private var hotKeys
    @Environment(\.settingsEditorDismiss) private var dismiss
    @State private var conflict: String?

    private var triggers: [HotKeyTrigger] { hotKeys.binding(for: action)?.triggers ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            SettingsEditorHeader(
                title: "Shortcuts", subtitle: "Any of these runs “\(hotKeys.displayName(of: action))”.")

            VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                ForEach(Array(triggers.enumerated()), id: \.offset) { index, trigger in
                    ShortcutTriggerRow(
                        action: action, index: index, trigger: trigger,
                        change: { change($0, at: index) })
                    Divider()
                }
                HStack(spacing: Theme.Spacing.md) {
                    ShortcutRecorder(action: action, index: triggers.count)
                    Text(triggers.isEmpty ? "Add a shortcut" : "Add another shortcut")
                        .foregroundStyle(.secondary)
                }
            }

            if let conflict {
                Text("Already used by \(conflict).")
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.destructive)
            }

            Text("When one key has several styles, Tinycast waits briefly to see which one you mean.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Done") { dismiss() }
                .buttonStyle(.modalAction(.primary))
                .keyboardShortcut(.defaultAction)
        }
        .padding(Theme.Spacing.dialogInset)
        .frame(width: Theme.Size.editorSheetWidth)
        .settingsEditorPanelSurface()
        .shortcutRecorderPopoverHost()
        .onDisappear { hotKeys.recordingAction = nil }
    }

    private func change(_ trigger: HotKeyTrigger?, at index: Int) {
        conflict = trigger.flatMap { owner(of: $0, at: index) }
        if conflict == nil { hotKeys.setTrigger(trigger, at: index, for: action) }
    }

    private func owner(of trigger: HotKeyTrigger, at index: Int) -> String? {
        hotKeys.conflictOwner(of: trigger, at: index, of: action)
    }
}

private struct ShortcutTriggerRow: View {
    let action: HotKeyAction
    let index: Int
    let trigger: HotKeyTrigger
    let change: (HotKeyTrigger?) -> Void

    @Environment(AppIndex.self) private var appIndex
    @State private var pickingApp = false

    private var style: PressStyle { trigger.press.style }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.md) {
                ShortcutRecorder(action: action, index: index)
                Stepper(value: taps, in: 1...PressStyle.maxTaps) {
                    Text(style.taps == 1 ? "Press once" : "Press \(style.taps) times")
                        .monospacedDigit()
                        .frame(minWidth: 96, alignment: .leading)
                }
                .fixedSize()
                Toggle("Hold", isOn: holds)
                    .toggleStyle(.checkbox)
                    .help("Runs while the last press is held down.")
                Spacer(minLength: 0)
                Button {
                    change(nil)
                } label: {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove")
                .accessibilityLabel("Remove")
            }
            apps
        }
    }

    private var apps: some View {
        HStack(spacing: Theme.Spacing.sm) {
            if trigger.apps.isEmpty {
                Text("In every app").foregroundStyle(.secondary)
            }
            ForEach(trigger.apps.sorted(), id: \.self) { bundleID in
                let (name, icon) = AppPresentation.resolve(bundleID: bundleID, in: appIndex)
                Button {
                    setApps(trigger.apps.subtracting([bundleID]))
                } label: {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("Remove \(name)")
                .accessibilityLabel("Remove \(name)")
            }
            Button(trigger.apps.isEmpty ? "Only in…" : "Add App…") { pickingApp = true }
                .controlSize(.small)
                .popover(isPresented: $pickingApp, arrowEdge: .bottom) {
                    AppPickerPopover(excluded: trigger.apps) { bundleID in
                        setApps(trigger.apps.union([bundleID]))
                        pickingApp = false
                    }
                }
        }
        .font(.callout)
    }

    private var taps: Binding<Int> {
        Binding(get: { style.taps }, set: { setStyle(PressStyle(taps: $0, holds: style.holds)) })
    }

    private var holds: Binding<Bool> {
        Binding(get: { style.holds }, set: { setStyle(PressStyle(taps: style.taps, holds: $0)) })
    }

    private func setStyle(_ style: PressStyle) {
        var trigger = trigger
        trigger.press = trigger.press.styled(style)
        change(trigger)
    }

    private func setApps(_ apps: Set<String>) {
        var trigger = trigger
        trigger.apps = apps
        change(trigger)
    }
}
