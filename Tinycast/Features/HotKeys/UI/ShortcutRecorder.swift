import AppKit
import SwiftUI

/// Deliberately not a focusable control. See docs/features/hotkeys.md#recorder.
struct ShortcutRecorder: View {
    private let action: HotKeyAction?
    private let physicalKey: RemapKey?
    private let accept: ((RemapKey) -> Bool)?
    /// Which trigger of the action this field shows; nil shows the first and offers the rest.
    private let index: Int?
    @State private var fieldID = UUID()

    init(action: HotKeyAction, index: Int? = nil, isQuiet: Bool = false) {
        self.action = action
        self.index = index
        self.isQuiet = isQuiet
        physicalKey = nil
        accept = nil
    }

    init(physicalKey: RemapKey?, accept: @escaping (RemapKey) -> Bool) {
        action = nil
        index = nil
        self.physicalKey = physicalKey
        self.accept = accept
    }

    /// Drops the empty well's fill: a column of identical pills reads louder than its rows.
    var isQuiet = false

    @Environment(HotKeyManager.self) private var hotKeys
    @Environment(\.shortcutDeepLink) private var deepLink
    @State private var hovered = false
    @State private var showsTriggers = false

    private var triggers: [HotKeyTrigger] { action.flatMap { hotKeys.binding(for: $0) }?.triggers ?? [] }

    private var trigger: HotKeyTrigger? {
        let index = index ?? 0
        return triggers.indices.contains(index) ? triggers[index] : nil
    }

    private var isRecording: Bool {
        if let action {
            return !showsTriggers && hotKeys.recordingAction == action && hotKeys.recordingIndex == index ?? 0
        }
        return hotKeys.physicalRecording == fieldID
    }

    private func toggle() {
        if isRecording {
            hotKeys.recordingAction = nil
        } else if let action {
            hotKeys.startRecording(action, at: index ?? 0)
        } else if let accept {
            hotKeys.recordPhysical(fieldID, accept: accept)
        }
    }

    /// Sits back a shade until pointed at, without reading as something you cannot press.
    private var unsetInk: Color {
        isRecording || !isQuiet || hovered
            ? Theme.Colors.textSecondary : Theme.Colors.textTertiary
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.menu, style: .continuous)
        // The width is kept either way, so a column of recorders stays aligned as they fill in.
        let showsFill =
            !isQuiet || isRecording || hovered || trigger != nil
        content
            .padding(.horizontal, Theme.Spacing.sm + 1)
            .frame(width: Theme.Size.shortcutRecorder, height: 24)
            .background(shape.fill(Theme.Colors.cardFill).opacity(showsFill ? 1 : 0))
            .background {
                if isRecording { ShortcutRecorderHitRegion(capture: hotKeys.capture) }
            }
            .overlay(shape.strokeBorder(Theme.Colors.cardStroke, lineWidth: 1))
            // An over-long binding truncates rather than resizing the field.
            .clipShape(shape)
            .contentShape(shape)
            .onTapGesture { toggle() }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggle() }
            .onHover { hovered = $0 }
            .anchorPreference(key: ShortcutRecorderAnchorKey.self, value: .bounds) {
                isRecording ? $0 : nil
            }
            // Rows are lazy: a recording row scrolled away must release the session.
            .onDisappear { if isRecording { hotKeys.recordingAction = nil } }
            // A reused table row can hand this field another action while the old one records.
            .onChange(of: action) { old, _ in
                if let old, hotKeys.recordingAction == old { hotKeys.recordingAction = nil }
            }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .settingsEditorPanel(isPresented: $showsTriggers) {
                if let action { ShortcutTriggersPanel(action: action) }
            }
            .contextMenu {
                if action != nil, index == nil {
                    Button("Edit Shortcuts…", systemImage: "keyboard") { showsTriggers = true }
                }
                if let action, let deepLink, let url = deepLink.url(action) {
                    Button("Copy Deeplink", systemImage: "link") { deepLink.copy(url) }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let action, let trigger {
            boundLabel(trigger, action: action)
        } else if let physicalKey, !isRecording {
            caps([physicalKey.title], prefix: nil)
        } else {
            Text(isRecording ? "Waiting for a shortcut…" : "Record Hotkey")
                .font(Theme.Typography.keyCap)
                .foregroundStyle(unsetInk)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func caps(_ keys: [String], prefix: String?) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, cap in
                KeyCapChip.Label(text: cap, prefix: prefix)
                    .font(Theme.Typography.keyCap)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.Spacing.xs)
                    .frame(
                        minWidth: Theme.Size.recorderKeyCap, minHeight: Theme.Size.recorderKeyCap
                    )
                    .background(
                        RoundedRectangle(
                            cornerRadius: Theme.Radius.recorderKeyCap, style: .continuous
                        )
                        .fill(Color.primary.opacity(0.08))
                    )
            }
        }
    }

    private func boundLabel(_ trigger: HotKeyTrigger, action: HotKeyAction) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            // A modifier-only binding is dead without the grant, so say so where the binding is.
            if hotKeys.modifierTapMonitor.needsAccessibility(for: trigger.press) {
                Button {
                    Permissions.openAccessibilitySettings()
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open “\(Permissions.appControlName)” settings")
                .help("Check “\(Permissions.appControlName)” for modifier-only shortcuts.")
            }
            caps(trigger.press.recorderKeycaps, prefix: trigger.press.recorderPrefix)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(trigger.press.keycaps.joined(separator: " "))
            if index == nil, triggers.count > 1 {
                Text(verbatim: "+\(triggers.count - 1)")
                    .font(Theme.Typography.keyCap)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        // Overlaid, not a row member, so it costs the caps no width.
        .overlay(alignment: .trailing) {
            HStack(spacing: Theme.Spacing.xs) {
                if index == nil {
                    Button {
                        showsTriggers = true
                    } label: {
                        Image(systemName: "ellipsis.circle.fill")
                    }
                    .help("Edit Shortcuts…")
                    .accessibilityLabel("Edit Shortcuts…")
                }
                Button {
                    hotKeys.setTrigger(nil, at: index ?? 0, for: action)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("Remove")
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .buttonStyle(.plain)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
        }
    }
}

private struct ShortcutRecorderHitRegion: NSViewRepresentable {
    let capture: ShortcutCaptureSession

    func makeNSView(context: Context) -> PassiveView {
        let view = PassiveView()
        view.capture = capture
        capture.setActiveRecorderView(view)
        return view
    }

    func updateNSView(_ view: PassiveView, context: Context) {
        if view.capture !== capture { view.capture?.clearActiveRecorderView(view) }
        view.capture = capture
        capture.setActiveRecorderView(view)
    }

    static func dismantleNSView(_ view: PassiveView, coordinator: ()) {
        view.capture?.clearActiveRecorderView(view)
    }

    final class PassiveView: NSView {
        weak var capture: ShortcutCaptureSession?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
