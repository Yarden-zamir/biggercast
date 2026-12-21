import SwiftUI

struct FunctionKeyPassthroughSection: View {
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings

    /// The main app runs the tap, so it alone knows whether the grant is there.
    private var status: FunctionKeyPassthrough.Status { mainApp.status.functionKeyPassthrough }

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.functionKeyPassthrough) {
                SettingsRowTitle(.keyRemappingFunctionKeys, "Ignore modifiers on F1 to F10")
                Text(
                    """
                    Hyper with F1 to F10 runs the same shortcut as the key alone. Any other modifier with \
                    F1 to F10 sends the plain key to the app in front.
                    """)
            }
            if settings.functionKeyPassthrough, status == .needsAccessibility {
                SettingsRow(
                    title: String(localized: "Status"),
                    subtitle: String(
                        localized: """
                            Tinycast needs Accessibility access to read F1 to F10. If it is already turned on there, \
                            remove Tinycast with − and add it again.
                            """),
                    subtitleLineLimit: 3
                ) {
                    HStack(spacing: Theme.Spacing.sm) {
                        ColorDot(color: Theme.Colors.warning)
                        Text(Permissions.appControlRequired).foregroundStyle(.secondary)
                        Button("Grant Access…") { Permissions.openAccessibilitySettings() }
                    }
                }
            }
        } header: {
            SettingsSectionHeader(.keyRemappingFunctionKeys)
        } footer: {
            Text("Shortcuts that use a modifier with F1 to F10, such as ⌘F5 for VoiceOver, stop working.")
        }
    }
}
