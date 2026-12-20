import Carbon.HIToolbox
import CoreGraphics

/// Decides what happens to F1–F10. See docs/features/hotkeys.md#function-key-passthrough.
struct FunctionKeyRouter: Sendable {
    enum Action: Equatable, Sendable {
        case pass
        /// Keep the event with these flags, so Carbon matches the plain F-key shortcut.
        case rewrite(CGEventFlags)
        /// Swallow the event and send a copy with these flags to the frontmost app only.
        case deliver(CGEventFlags)
    }

    private enum Route: Sendable {
        case shortcut, plain
    }

    static let keyCodes: Set<Int64> = Set(
        [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10].map(Int64.init))

    static let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    /// The left and right device bits (`NX_DEVICE…KEYMASK`) that ride along with the four modifiers.
    private static let deviceModifierBits: UInt64 = 0x207F

    /// The key's release follows its press, even when a modifier was let go first.
    private var held: [Int64: Route] = [:]

    static func withoutModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        CGEventFlags(rawValue: flags.rawValue & ~(modifiers.rawValue | deviceModifierBits))
    }

    mutating func route(keyDown: Bool, keyCode: Int64, flags: CGEventFlags) -> Action {
        guard Self.keyCodes.contains(keyCode) else { return .pass }
        if !keyDown, let route = held.removeValue(forKey: keyCode) { return action(for: route, flags) }
        let pressed = flags.intersection(Self.modifiers)
        let route: Route? =
            pressed.isEmpty ? nil : pressed == Self.modifiers ? .shortcut : .plain
        if keyDown { held[keyCode] = route }
        return route.map { action(for: $0, flags) } ?? .pass
    }

    private func action(for route: Route, _ flags: CGEventFlags) -> Action {
        switch route {
        case .shortcut: .rewrite(Self.withoutModifiers(flags))
        case .plain: .deliver(Self.withoutModifiers(flags))
        }
    }
}
