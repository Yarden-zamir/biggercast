import Foundation

/// One way to press keys: what a recorder captures, plus how often and whether the last press holds.
enum HotKeyPress: Hashable, Sendable, Codable {
    case combo(KeyShortcut)
    case doubleTap(DoubleTapModifier)
    case modifier(ModifierKey)
    case doubleModifier(ModifierKey)
    case globe
    case doubleGlobe
    /// Every style the cases above cannot say. Build one with `styled`, which keeps one spelling each.
    case gesture(KeyGesture)

    var gesture: KeyGesture? {
        switch self {
        case .combo(let shortcut): KeyGesture(key: .combo(shortcut))
        case .doubleTap: nil
        case .modifier(let key): KeyGesture(key: .modifier(key))
        case .doubleModifier(let key): KeyGesture(key: .modifier(key), style: PressStyle(taps: 2))
        case .globe: KeyGesture(key: .modifier(.globe))
        case .doubleGlobe: KeyGesture(key: .modifier(.globe), style: PressStyle(taps: 2))
        case .gesture(let gesture): gesture
        }
    }

    init(_ gesture: KeyGesture) {
        switch (gesture.key, gesture.style) {
        case (.combo(let shortcut), .single): self = .combo(shortcut)
        case (.modifier(let key), .single): self = key.singlePress
        case (.modifier(let key), .double): self = key.doublePress
        default: self = .gesture(gesture)
        }
    }

    var style: PressStyle { gesture?.style ?? .double }

    /// The same key pressed another way. A side-agnostic double press keeps its key's left side.
    func styled(_ style: PressStyle) -> HotKeyPress {
        if case .doubleTap(let modifier) = self {
            guard style != .double, let key = ModifierKey.allCases.first(where: { $0.modifier == modifier })
            else { return self }
            return HotKeyPress(KeyGesture(key: .modifier(key), style: style))
        }
        guard var gesture else { return self }
        gesture.style = style
        return HotKeyPress(gesture)
    }

    var shortcut: KeyShortcut? {
        if case .combo(let shortcut) = gesture?.key { return shortcut }
        return nil
    }

    var usesModifierTapMonitor: Bool { shortcut == nil }

    func retargetingHyper(includesShift: Bool) -> HotKeyPress {
        guard var gesture, case .combo(let shortcut) = gesture.key else { return self }
        gesture.key = .combo(shortcut.retargetingHyper(includesShift: includesShift))
        return HotKeyPress(gesture)
    }

    private var modifierKeys: Set<ModifierKey> {
        if case .doubleTap(let modifier) = self {
            return Set(ModifierKey.allCases.filter { $0.modifier == modifier })
        }
        if case .modifier(let key) = gesture?.key { return [key] }
        return []
    }

    func conflicts(with other: Self) -> Bool {
        if self == other { return true }
        guard !modifierKeys.isDisjoint(with: other.modifierKeys) else { return false }
        return style == other.style || hidesLongerCount(of: other) || other.hidesLongerCount(of: self)
    }

    /// The side-agnostic double press runs on the second release, so no third press is ever counted.
    private func hidesLongerCount(of other: Self) -> Bool {
        if case .doubleTap = self { return other.style.taps > 2 }
        return false
    }

    /// The key's caps once, for a site that says the style in words.
    @MainActor var keyKeycaps: [String] {
        switch gesture?.key {
        case .combo(let shortcut): shortcut.keycaps
        case .modifier(let key): key.keycaps
        case nil: Array(keycaps.prefix(1))
        }
    }

    /// One string per keycap, so every display site renders all presses through one path.
    @MainActor var keycaps: [String] {
        switch self {
        case .combo(let shortcut): return shortcut.keycaps
        case .doubleTap(let modifier): return modifier.keycaps
        case .modifier(let key): return key.keycaps
        case .doubleModifier(let key):
            return key.modifier?.keycaps ?? [ModifierKey.globeGlyph, ModifierKey.globeGlyph]
        case .globe: return [ModifierKey.globeGlyph]
        case .doubleGlobe: return [ModifierKey.globeGlyph, ModifierKey.globeGlyph]
        case .gesture(let gesture): return keyKeycaps + [gesture.style.symbol]
        }
    }

    var recorderPrefix: String? {
        guard case .modifier(let key) = self else { return nil }
        return key.side.map { String($0.prefix(1)) }
    }

    @MainActor var recorderKeycaps: [String] {
        recorderPrefix == nil ? keycaps : Array(keycaps.dropFirst())
    }
}

/// A key or chord together with how it is pressed.
struct KeyGesture: Hashable, Sendable, Codable {
    enum Key: Hashable, Sendable, Codable {
        case combo(KeyShortcut)
        case modifier(ModifierKey)
    }

    var key: Key
    var style = PressStyle.single
}

/// How often a key is pressed in a row, and whether the last press is held.
struct PressStyle: Hashable, Sendable, Codable {
    static let single = PressStyle(taps: 1)
    static let double = PressStyle(taps: 2)
    static let maxTaps = 9

    let taps: Int
    let holds: Bool

    init(taps: Int, holds: Bool = false) {
        self.taps = min(max(taps, 1), Self.maxTaps)
        self.holds = holds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            taps: try container.decode(Int.self, forKey: .taps),
            holds: try container.decode(Bool.self, forKey: .holds))
    }

    /// The compact suffix keycaps show: `×3` for three presses, `…` for a press that is held.
    var symbol: String { (taps > 1 ? "×\(taps)" : "") + (holds ? "…" : "") }
}
