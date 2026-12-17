import SwiftUI

struct KeyRemapSettingsSection: View {
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings

    @State private var adding = false
    @State private var source: RemapKey?
    @State private var destination: RemapKey?
    @State private var scope = KeyboardScope.all

    /// The main app writes the mappings, so it alone can say where they landed.
    private var report: KeyRemapReport { mainApp.status.keyRemapping }

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.keyRemappingEnabled) {
                SettingsRowTitle(.keyRemappingKeys, "Remap keys")
                Text("Turning this off puts every key back.")
            }

            if settings.keyRemappingEnabled {
                StatusRow(report: report)
                if report.needsInputMonitoring {
                    Button("Open Input Monitoring") { Permissions.openInputMonitoringSettings() }
                }
            }
        } header: {
            SettingsSectionHeader(.keyRemappingKeys)
        } footer: {
            if report.karabinerRunning {
                Text("Karabiner-Elements is running. Keyboards it manages ignore these remaps.")
            }
        }

        Section {
            ForEach(Array(settings.keyRemaps.enumerated()), id: \.offset) { index, remap in
                let value = binding(at: index, showing: remap)
                KeyRemapRow(
                    source: value.source.optional(), destination: value.destination.optional(),
                    scope: value.keyboards, note: note(for: index)
                ) {
                    if settings.keyRemaps.indices.contains(index) { settings.keyRemaps.remove(at: index) }
                }
            }
            if adding {
                KeyRemapRow(source: $source, destination: $destination, scope: $scope, note: nil) {
                    adding = false
                }
                HStack {
                    Spacer()
                    Button("Cancel") { adding = false }
                    Button("Add Remap") {
                        guard let source, let destination else { return }
                        settings.keyRemaps.append(
                            KeyRemap(source: source, destination: destination, keyboards: scope))
                        adding = false
                    }
                    .disabled(source == nil || destination == nil)
                }
            } else {
                Button("Add Remap", systemImage: "plus") {
                    source = nil
                    destination = nil
                    scope = .all
                    adding = true
                }
            }
        } header: {
            Text("Mappings")
        } footer: {
            Text(
                "Record the key you press, then the key it should send. Use the menu for keys you can’t press."
            )
        }
        .onAppear { mainApp.send(.inspectKeyRemapping) }
    }

    /// Bounds-checked, because a removed row can still render once with its old index.
    private func binding(at index: Int, showing remap: KeyRemap) -> Binding<KeyRemap> {
        Binding {
            settings.keyRemaps.indices.contains(index) ? settings.keyRemaps[index] : remap
        } set: { newValue in
            guard settings.keyRemaps.indices.contains(index) else { return }
            let old = settings.keyRemaps[index]
            settings.keyRemaps[index] =
                newValue.source == old.source ? newValue : old.withSource(newValue.source)
        }
    }

    private func note(for index: Int) -> String? {
        switch report.issues[index] {
        case .reservedByHyperKey: return String(localized: "The Hyper Key uses this key.")
        case .duplicate: return String(localized: "An earlier remap already changes this key.")
        case nil: break
        }
        guard settings.keyRemappingEnabled, report.status == .active else { return nil }
        if let keyboards = report.takenOver[index] {
            return String(
                localized: "Another app now remaps this key on \(keyboards.formatted(.list(type: .and))).")
        }
        if report.unconfirmed.contains(index) { return String(localized: "Not applied") }
        if report.unverifiable.contains(index) { return String(localized: "Unable to verify") }
        if settings.keyRemaps.indices.contains(index), settings.keyRemaps[index].isUnchanged { return nil }
        guard let keyboards = report.keyboards[index], !keyboards.isEmpty else {
            return String(localized: "No matching keyboard is connected.")
        }
        return keyboards.formatted(.list(type: .and))
    }

    private struct StatusRow: View {
        let report: KeyRemapReport

        var body: some View {
            SettingsRow(title: String(localized: "Status"), subtitle: detail, subtitleLineLimit: 3) {
                HStack(spacing: Theme.Spacing.sm) {
                    ColorDot(color: tint)
                    Text(title).foregroundStyle(.secondary)
                }
            }
        }

        private var title: String {
            switch report.status {
            case .off: String(localized: "Off")
            case .active:
                if report.needsReview {
                    String(localized: "Check mappings")
                } else {
                    String(localized: "Active")
                }
            case .blocked: String(localized: "Blocked")
            case .unavailable: String(localized: "Unavailable")
            case .recording, .paused: String(localized: "Paused")
            }
        }

        private var detail: String? {
            if report.needsInputMonitoring {
                return String(localized: "Allow Tinycast in Input Monitoring, then quit and reopen Tinycast.")
            }
            return switch report.status {
            case .off: String(localized: "Add a remap and pick the key it sends.")
            case .blocked(let appName):
                String(localized: "\(appName) is remapping keys. Quit it to remap them here.")
            case .unavailable: String(localized: "No keyboard accepted the remaps.")
            case .recording: String(localized: "Press one key")
            case .paused: String(localized: "Keys work normally while another user is logged in.")
            case .active: nil
            }
        }

        private var tint: Color {
            switch report.status {
            case .active: report.needsReview ? Theme.Colors.warning : Theme.Colors.success
            case .off, .paused, .recording: Theme.Colors.warning
            case .blocked, .unavailable: Theme.Colors.destructive
            }
        }
    }
}

private extension Binding where Value == RemapKey {
    func optional() -> Binding<RemapKey?> {
        Binding<RemapKey?>(get: { wrappedValue }, set: { if let key = $0 { wrappedValue = key } })
    }
}

struct KeyRemapRow: View {
    @Binding var source: RemapKey?
    @Binding var destination: RemapKey?
    @Binding var scope: KeyboardScope
    let note: String?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.sm) {
                field($source, isSource: true)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                field($destination, isSource: false)
                Spacer(minLength: 0)
                Picker("Keyboards", selection: $scope) {
                    Text("All keyboards").tag(KeyboardScope.all)
                    Text("Built-in keyboard").tag(KeyboardScope.builtIn)
                    Text("External keyboards").tag(KeyboardScope.external)
                }
                .labelsHidden()
                .fixedSize()
                Button(action: remove) {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove")
                .accessibilityLabel("Remove")
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func field(_ key: Binding<RemapKey?>, isSource: Bool) -> some View {
        let label = isSource ? String(localized: "From") : String(localized: "To")
        return HStack(spacing: Theme.Spacing.xxs) {
            ShortcutRecorder(physicalKey: key.wrappedValue) { recorded in
                guard isSource || recorded.isDestination else { return false }
                key.wrappedValue = recorded
                return true
            }
            .accessibilityLabel(label)
            .accessibilityValue(key.wrappedValue?.title ?? String(localized: "Record Hotkey"))
            Menu {
                if !isSource, let source, source.isDestination {
                    Button("Unchanged") { key.wrappedValue = source }
                    Divider()
                }
                ForEach(RemapKey.all.filter { isSource || $0.isDestination }) { item in
                    Button {
                        key.wrappedValue = item
                    } label: {
                        Text(verbatim: item.title)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(label)
        }
    }
}
