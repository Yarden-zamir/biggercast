import Foundation

/// One press that runs an action, everywhere or only while one of `apps` is in front.
struct HotKeyTrigger: Hashable, Sendable, Codable {
    var press: HotKeyPress
    /// Bundle identifiers; empty means everywhere.
    var apps: Set<String> = []

    func applies(in app: String?) -> Bool {
        apps.isEmpty || app.map(apps.contains) == true
    }

    /// Two triggers may share a press only when no app hears both.
    func conflicts(with other: Self) -> Bool {
        guard apps.isEmpty || other.apps.isEmpty || !apps.isDisjoint(with: other.apps) else { return false }
        return press.conflicts(with: other.press)
    }
}

/// Everything that runs one action. Never empty: an action without a trigger has no binding.
struct HotKeyBinding: Hashable, Sendable {
    let triggers: [HotKeyTrigger]

    /// Drops a trigger that repeats an earlier one, so an action never conflicts with itself.
    init?(_ triggers: [HotKeyTrigger]) {
        var kept: [HotKeyTrigger] = []
        for trigger in triggers where !kept.contains(where: trigger.conflicts) { kept.append(trigger) }
        guard !kept.isEmpty else { return nil }
        self.triggers = kept
    }

    init(_ press: HotKeyPress) {
        triggers = [HotKeyTrigger(press: press)]
    }

    static func combo(_ shortcut: KeyShortcut) -> Self { Self(.combo(shortcut)) }
    static func doubleTap(_ modifier: DoubleTapModifier) -> Self { Self(.doubleTap(modifier)) }
    static func modifier(_ key: ModifierKey) -> Self { Self(.modifier(key)) }
    static func doubleModifier(_ key: ModifierKey) -> Self { Self(.doubleModifier(key)) }
    static let globe = Self(.globe)
    static let doubleGlobe = Self(.doubleGlobe)

    /// The first trigger, which is the one a launcher row and a recorder field show.
    var primary: HotKeyTrigger { triggers[0] }

    @MainActor var keycaps: [String] { primary.press.keycaps }

    var shortcut: KeyShortcut? { primary.press.shortcut }

    var usesModifierTapMonitor: Bool { triggers.contains { $0.press.usesModifierTapMonitor } }

    func conflicts(with other: Self) -> Bool {
        triggers.contains { trigger in other.triggers.contains(where: trigger.conflicts) }
    }

    /// The same binding with one trigger replaced, added at the end, or removed.
    func replacing(at index: Int, with trigger: HotKeyTrigger?) -> HotKeyBinding? {
        var triggers = triggers
        if triggers.indices.contains(index) {
            if let trigger { triggers[index] = trigger } else { triggers.remove(at: index) }
        } else if let trigger {
            triggers.append(trigger)
        }
        return HotKeyBinding(triggers)
    }
}

/// One plain press keeps the shape every earlier build wrote; anything else is a list of triggers.
extension HotKeyBinding: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let press = try? container.decode(HotKeyPress.self) {
            self.init(press)
            return
        }
        guard let binding = Self(try container.decode([HotKeyTrigger].self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "No triggers")
        }
        self = binding
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if triggers.count == 1, primary.apps.isEmpty {
            try container.encode(primary.press)
        } else {
            try container.encode(triggers)
        }
    }
}
