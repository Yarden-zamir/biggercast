import Foundation

/// A physical key a remap can name: a stable token for storage and its HID usage for the write.
struct RemapKey: Hashable, Sendable, Identifiable {
    let id: String
    /// Packed as `page << 32 | usage`, the shape `HIDKeyMapping` writes.
    let usage: UInt64
    let title: String

    init(_ id: String, _ usage: UInt64, _ title: String) {
        self.id = id
        self.usage = usage
        self.title = title
    }

    static func named(_ id: String) -> RemapKey? { byID[id] }

    static func withUsage(_ usage: UInt64) -> RemapKey? { byUsage[usage] }

    /// Every key a remap can use, in the order the pickers list them.
    static let all: [RemapKey] = modifiers + special + functionKeys + characters

    static let capsLock = keyboard("capsLock", 0x39, String(localized: "Caps Lock (⇪)"))
    static let grave = keyboard("grave", 0x35, "` ~")
    /// Apple's ISO keyboards report the key left of 1 as Non-US Backslash.
    static let section = keyboard("section", 0x64, "§ ±")
    /// macOS treats a Globe press only as a source; a key remapped to it does not act as Globe.
    static let globe = RemapKey("globe", 0xFF_0000_0003, String(localized: "Globe (fn)"))

    private static let modifiers: [RemapKey] = [
        capsLock,
        keyboard("leftControl", 0xE0, String(localized: "Left Control (⌃)")),
        keyboard("leftShift", 0xE1, String(localized: "Left Shift (⇧)")),
        keyboard("leftOption", 0xE2, String(localized: "Left Option (⌥)")),
        keyboard("leftCommand", 0xE3, String(localized: "Left Command (⌘)")),
        keyboard("rightControl", 0xE4, String(localized: "Right Control (⌃)")),
        keyboard("rightShift", 0xE5, String(localized: "Right Shift (⇧)")),
        keyboard("rightOption", 0xE6, String(localized: "Right Option (⌥)")),
        keyboard("rightCommand", 0xE7, String(localized: "Right Command (⌘)")),
        globe
    ]

    /// Keys people roll over while typing, where a quick overlap must never become a chord.
    var isTypingKey: Bool { id == "space" || Self.characters.contains(self) }

    private static let special: [RemapKey] = [
        keyboard("escape", 0x29, "esc"),
        keyboard("tab", 0x2B, "⇥"),
        keyboard("return", 0x28, "↩"),
        keyboard("space", 0x2C, String(localized: "Space")),
        keyboard("delete", 0x2A, "⌫"),
        keyboard("forwardDelete", 0x4C, "⌦"),
        keyboard("printScreen", 0x46, String(localized: "Print Screen")),
        keyboard("application", 0x65, String(localized: "Menu (≣)")),
        keyboard("home", 0x4A, "↖"),
        keyboard("end", 0x4D, "↘"),
        keyboard("pageUp", 0x4B, "⇞"),
        keyboard("pageDown", 0x4E, "⇟"),
        keyboard("left", 0x50, "←"),
        keyboard("right", 0x4F, "→"),
        keyboard("up", 0x52, "↑"),
        keyboard("down", 0x51, "↓")
    ]

    private static let functionKeys: [RemapKey] =
        (1...12).map { keyboard("f\($0)", 0x3A + UInt64($0 - 1), "F\($0)") }
        + (13...24).map { keyboard("f\($0)", 0x68 + UInt64($0 - 13), "F\($0)") }

    private static let characters: [RemapKey] =
        [grave, section]
        + zip("abcdefghijklmnopqrstuvwxyz", 0x04...).map { keyboard(String($0), UInt64($1), $0.uppercased()) }
        + zip("1234567890", 0x1E...).map { keyboard("digit\($0)", UInt64($1), String($0)) }
        + [
            keyboard("minus", 0x2D, "- _"), keyboard("equal", 0x2E, "= +"),
            keyboard("leftBracket", 0x2F, "[ {"), keyboard("rightBracket", 0x30, "] }"),
            keyboard("backslash", 0x31, "\\ |"), keyboard("semicolon", 0x33, "; :"),
            keyboard("quote", 0x34, "' \""), keyboard("comma", 0x36, ", <"),
            keyboard("period", 0x37, ". >"), keyboard("slash", 0x38, "/ ?")
        ]

    private static func keyboard(_ id: String, _ usage: UInt64, _ title: String) -> RemapKey {
        RemapKey(id, 0x7_0000_0000 | usage, title)
    }

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    private static let byUsage = Dictionary(uniqueKeysWithValues: all.map { ($0.usage, $0) })
}

extension HyperKeyPhysicalKey {
    /// The same key in the remap catalog, whose ids spell Hyper's keys the same way.
    var remapKey: RemapKey? { RemapKey.named(rawValue) }
}
