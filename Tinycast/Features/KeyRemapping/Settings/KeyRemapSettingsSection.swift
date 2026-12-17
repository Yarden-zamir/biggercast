import SwiftUI

struct KeyRemapSettingsSection: View {
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings

    /// The main app writes the mappings, so it alone can say where they landed.
    private var report: KeyRemapReport { mainApp.status.keyRemapping }

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.keyRemappingEnabled) {
                SettingsRowTitle(.generalKeyRemapping, "Remap keys")
                Text("Turning this off puts every key back.")
            }

            if settings.keyRemappingEnabled {
                StatusRow(report: report)
            }

            ForEach(Array(settings.keyRemaps.enumerated()), id: \.offset) { index, remap in
                KeyRemapRow(
                    remap: binding(at: index, showing: remap), note: note(for: index),
                    remove: {
                        if settings.keyRemaps.indices.contains(index) { settings.keyRemaps.remove(at: index) }
                    })
            }

            Button("Add Remap") {
                // Unchanged until a destination is picked, so adding a row alters nothing.
                settings.keyRemaps.append(KeyRemap(source: Self.newSource, destination: Self.newSource))
            }
        } header: {
            SettingsSectionHeader(.generalKeyRemapping)
        } footer: {
            if report.karabinerRunning {
                Text("Karabiner-Elements is running. Keyboards it manages ignore these remaps.")
            }
        }
        .onAppear { mainApp.send(.inspectKeyRemapping) }
    }

    /// A key no Hyper Key uses, so a new row starts without a conflict.
    private static let newSource = RemapKey.named("f13") ?? .capsLock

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
            case .active: String(localized: "Active")
            case .blocked: String(localized: "Blocked")
            case .unavailable: String(localized: "Unavailable")
            case .paused: String(localized: "Paused")
            }
        }

        private var detail: String? {
            switch report.status {
            case .off: String(localized: "Add a remap and pick the key it sends.")
            case .blocked(let appName):
                String(localized: "\(appName) is remapping keys. Quit it to remap them here.")
            case .unavailable: String(localized: "No keyboard accepted the remaps.")
            case .paused: String(localized: "Keys work normally while another user is logged in.")
            case .active: nil
            }
        }

        private var tint: Color {
            switch report.status {
            case .active: Theme.Colors.success
            case .off, .paused: Theme.Colors.warning
            case .blocked, .unavailable: Theme.Colors.destructive
            }
        }
    }
}

private struct KeyRemapRow: View {
    @Binding var remap: KeyRemap
    let note: String?
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.sm) {
                Picker("From", selection: $remap.source) {
                    ForEach(RemapKey.all) { Text(verbatim: $0.title).tag($0) }
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("To", selection: $remap.destination) {
                    Text("Unchanged").tag(remap.source)
                    Divider()
                    ForEach(RemapKey.all.filter { $0.isDestination && $0 != remap.source }) {
                        Text(verbatim: $0.title).tag($0)
                    }
                }
                Picker("Keyboards", selection: $remap.keyboards) {
                    Text("All keyboards").tag(KeyboardScope.all)
                    Text("Built-in keyboard").tag(KeyboardScope.builtIn)
                    Text("External keyboards").tag(KeyboardScope.external)
                }
                Spacer(minLength: 0)
                Button(action: remove) {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove")
                .accessibilityLabel("Remove")
            }
            .labelsHidden()
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
