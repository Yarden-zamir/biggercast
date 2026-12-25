import SwiftUI

struct KeyRemapSettingsSection: View {
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings

    @State private var adding = false
    @State private var source: RemapKey?
    @State private var destination: RemapKey?
    @State private var hold: RemapKey?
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
                if report.holdBlocker == .needsAccessibility {
                    Button("Open “\(Permissions.appControlName)” settings") {
                        Permissions.openAccessibilitySettings()
                    }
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
                    hold: value.hold, scope: value.keyboards, note: note(for: index)
                ) {
                    if settings.keyRemaps.indices.contains(index) { settings.keyRemaps.remove(at: index) }
                }
            }
            if adding {
                KeyRemapRow(
                    source: $source, destination: $destination, hold: $hold, scope: $scope, note: nil
                ) {
                    adding = false
                }
                HStack {
                    Spacer()
                    Button("Cancel") { adding = false }
                    Button("Add Remap") {
                        guard let source, let destination else { return }
                        settings.keyRemaps.append(
                            KeyRemap(source: source, destination: destination, hold: hold, keyboards: scope))
                        adding = false
                    }
                    .disabled(source == nil || destination == nil)
                }
            } else {
                Button("Add Remap", systemImage: "plus") {
                    source = nil
                    destination = nil
                    hold = nil
                    scope = .all
                    adding = true
                }
            }
        } header: {
            Text("Mappings")
        } footer: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(
                    "Record the key you press, then the key it should send. Use the menu for keys you can’t press."
                )
                Text("To send another key while held, choose Add Hold Key in the second menu.")
            }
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
        case .noFreeCarrier:
            return String(
                localized:
                    "Not applied. A hold needs a free key from F13 to F20, and your remaps and shortcuts use all."
            )
        case nil: break
        }
        guard settings.keyRemappingEnabled, report.status == .active else { return nil }
        if let keyboards = report.takenOver[index] {
            return String(
                localized: "Another app now remaps this key on \(keyboards.formatted(.list(type: .and))).")
        }
        let remap = settings.keyRemaps.indices.contains(index) ? settings.keyRemaps[index] : nil
        if remap?.hold != nil {
            switch report.holdBlocker {
            case .needsAccessibility:
                return String(
                    localized:
                        "Only the tap works. Allow Tinycast under “\(Permissions.appControlName)” in System Settings."
                )
            case .secureInput: return String(localized: "Secure Input is on, so only the tap works.")
            case .paused, nil: break
            }
        }
        if report.unconfirmed.contains(index) { return String(localized: "Not applied") }
        if report.unverifiable.contains(index) { return String(localized: "Unable to verify") }
        if let remap, remap.isUnchanged, remap.hold == nil { return nil }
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
    @Binding var hold: RemapKey?
    @Binding var scope: KeyboardScope
    let note: String?
    let remove: () -> Void

    @State private var addingHold = false

    private enum Field {
        case source, destination, hold

        var label: String {
            switch self {
            case .source: String(localized: "From")
            case .destination: String(localized: "To")
            case .hold: String(localized: "While held")
            }
        }

        func offers(_ key: RemapKey) -> Bool {
            switch self {
            case .source: true
            case .destination: key.isDestination
            case .hold: key.canBeHeld
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.sm) {
                field($source, .source)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                field($destination, .destination)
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
            if hold != nil || addingHold {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("While held").foregroundStyle(.secondary)
                    field($hold, .hold)
                }
            }
            if let source, let destination, let hold {
                Text("Tap \(source.title) for \(destination.title). Hold it for \(hold.title).")
                    .font(.caption).foregroundStyle(.secondary)
                if source.isTypingKey {
                    Text(
                        "If Tinycast crashes, this key stops typing until Tinycast opens again or you restart the Mac."
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.warning)
                }
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        // Rows are keyed by position, so an open empty field must not move to the next remap.
        .onChange(of: source) { addingHold = false }
    }

    private func field(_ key: Binding<RemapKey?>, _ field: Field) -> some View {
        HStack(spacing: Theme.Spacing.xxs) {
            ShortcutRecorder(physicalKey: key.wrappedValue) { recorded in
                guard field.offers(recorded) else { return false }
                key.wrappedValue = recorded
                return true
            }
            .accessibilityLabel(field.label)
            .accessibilityValue(key.wrappedValue?.title ?? String(localized: "Record Hotkey"))
            Menu {
                if field == .destination {
                    if let source, source.isDestination {
                        Button("Unchanged") { key.wrappedValue = source }
                    }
                    if hold == nil { Button("Add Hold Key") { addingHold = true } }
                    Divider()
                }
                if field == .hold {
                    Button("None") {
                        key.wrappedValue = nil
                        addingHold = false
                    }
                    Divider()
                }
                ForEach(RemapKey.all.filter(field.offers)) { item in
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
            .accessibilityLabel(field.label)
        }
    }
}
