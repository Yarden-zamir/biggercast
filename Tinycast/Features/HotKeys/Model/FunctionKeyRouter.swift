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

    enum Route: Sendable {
        case pass, shortcut, plain
    }

    static let keyCodes: Set<Int64> = Set(
        [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10].map(Int64.init))

    static let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    /// Left and right device bits (`NX_DEVICE…KEYMASK`) that come with the four modifiers.
    private static let deviceModifierBits: UInt64 = 0x207F

    /// Chords that count as Hyper: all four, plus ⌃⌥⌘ when the Hyper Key leaves out Shift.
    var hyperChords: Set<UInt64> = [modifiers.rawValue]

    /// Decided once per press, so its repeats and release go the same way whatever changes mid-hold.
    private var held: [Int64: Route] = [:]

    static func withoutModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        CGEventFlags(rawValue: flags.rawValue & ~(modifiers.rawValue | deviceModifierBits))
    }

    mutating func route(
        keyDown: Bool, isRepeat: Bool = false, keyCode: Int64, flags: CGEventFlags
    )
        -> Action
    {
        guard Self.keyCodes.contains(keyCode) else { return .pass }
        let route: Route
        if keyDown {
            route = isRepeat ? held[keyCode] ?? decide(flags) : decide(flags)
            held[keyCode] = route
        } else {
            route = held.removeValue(forKey: keyCode) ?? decide(flags)
        }
        switch route {
        case .pass: return .pass
        case .shortcut: return .rewrite(Self.withoutModifiers(flags))
        case .plain: return .deliver(Self.withoutModifiers(flags))
        }
    }

    private func decide(_ flags: CGEventFlags) -> Route {
        let pressed = flags.intersection(Self.modifiers)
        if pressed.isEmpty { return .pass }
        return hyperChords.contains(pressed.rawValue) ? .shortcut : .plain
    }
}
