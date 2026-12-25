import AppKit
import Carbon.HIToolbox

/// AppKit reports virtual key codes. UserKeyMapping needs the physical USB usage.
extension RemapKey {
    static func recorded(_ code: Int) -> Self? {
        if code == kVK_ISO_Section { return .section }
        if code == kVK_ANSI_Grave { return .grave }
        if code == kVK_Function { return .globe }
        guard let usage = keyboardUsages[code] else { return nil }
        return withUsage(0x7_0000_0000 | usage)
    }

    /// The code an event for this key carries; nil where macOS has none.
    var virtualKeyCode: Int? {
        switch id {
        // macOS reports Print Screen as F13.
        case "printScreen": kVK_F13
        case "application": kVK_ContextualMenu
        case "section": kVK_ISO_Section
        case "grave": kVK_ANSI_Grave
        default: Self.keyCodes[usage]
        }
    }

    private static let keyCodes = Dictionary(
        uniqueKeysWithValues: keyboardUsages.map { (0x7_0000_0000 | $0.value, $0.key) })

    private static let keyboardUsages: [Int: UInt64] = {
        var result: [Int: UInt64] = [
            kVK_Return: 0x28, kVK_Escape: 0x29, kVK_Delete: 0x2A, kVK_Tab: 0x2B, kVK_Space: 0x2C,
            kVK_ANSI_Minus: 0x2D, kVK_ANSI_Equal: 0x2E, kVK_ANSI_LeftBracket: 0x2F,
            kVK_ANSI_RightBracket: 0x30, kVK_ANSI_Backslash: 0x31, kVK_ANSI_Semicolon: 0x33,
            kVK_ANSI_Quote: 0x34, kVK_ANSI_Comma: 0x36, kVK_ANSI_Period: 0x37, kVK_ANSI_Slash: 0x38,
            kVK_CapsLock: 0x39, kVK_Home: 0x4A, kVK_PageUp: 0x4B, kVK_ForwardDelete: 0x4C,
            kVK_End: 0x4D, kVK_PageDown: 0x4E, kVK_RightArrow: 0x4F, kVK_LeftArrow: 0x50,
            kVK_DownArrow: 0x51, kVK_UpArrow: 0x52, kVK_Control: 0xE0, kVK_Shift: 0xE1,
            kVK_Option: 0xE2, kVK_Command: 0xE3, kVK_RightControl: 0xE4, kVK_RightShift: 0xE5,
            kVK_RightOption: 0xE6, kVK_RightCommand: 0xE7
        ]
        let groups: [(UInt64, [Int])] = [
            (
                0x04,
                [
                    kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
                    kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
                    kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
                    kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
                    kVK_ANSI_Y, kVK_ANSI_Z
                ]
            ),
            (
                0x1E,
                [
                    kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0
                ]
            ),
            (
                0x3A,
                [
                    kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
                    kVK_F9, kVK_F10, kVK_F11, kVK_F12
                ]
            ),
            (0x68, [kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20])
        ]
        for (first, codes) in groups {
            for (index, code) in codes.enumerated() { result[code] = first + UInt64(index) }
        }
        return result
    }()
}
