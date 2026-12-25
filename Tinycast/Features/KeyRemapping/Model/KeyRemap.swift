import Foundation

/// Which keyboards a remap covers. A built-in or external remap overrides an all-keyboards one.
enum KeyboardScope: String, CaseIterable, Codable, Sendable {
    case all, builtIn, external

    var classes: [KeyboardClass] {
        switch self {
        case .all: KeyboardClass.allCases
        case .builtIn: [.builtIn]
        case .external: [.external]
        }
    }
}

enum KeyboardClass: String, CaseIterable, Codable, Sendable {
    case builtIn, external
}

/// One physical key sent as another. A destination equal to its source leaves the key unchanged.
struct KeyRemap: Equatable, Sendable {
    var source: RemapKey
    var destination: RemapKey
    /// Sent instead of `destination` while the source is held down; nil for a plain remap.
    var hold: RemapKey?
    var keyboards: KeyboardScope

    var isUnchanged: Bool { source == destination }

    /// An Unchanged remap stays Unchanged, so picking a source never remaps the old key by accident.
    func withSource(_ source: RemapKey) -> KeyRemap {
        KeyRemap(
            source: source, destination: isUnchanged && source.isDestination ? source : destination,
            hold: hold, keyboards: keyboards)
    }

    init(source: RemapKey, destination: RemapKey, hold: RemapKey? = nil, keyboards: KeyboardScope = .all) {
        self.source = source
        self.destination = destination
        self.hold = hold
        self.keyboards = keyboards
    }

    /// Nil for a key this build does not list, so a typo or a newer build's key is dropped.
    init?(fields: [String: String]) {
        guard let source = fields["from"].flatMap(RemapKey.named),
            let destination = fields["to"].flatMap(RemapKey.named),
            destination.isDestination,
            let keyboards = fields["keyboards"].flatMap(KeyboardScope.init)
        else { return nil }
        var hold: RemapKey?
        if let id = fields["hold"] {
            guard let key = RemapKey.named(id), key.canBeHeld else { return nil }
            hold = key
        }
        self.init(source: source, destination: destination, hold: hold, keyboards: keyboards)
    }

    var fields: [String: String] {
        var fields = ["from": source.id, "to": destination.id, "keyboards": keyboards.rawValue]
        fields["hold"] = hold?.id
        return fields
    }
}

extension RemapKey {
    /// Globe is offered only as a source, the one direction macOS honours.
    var isDestination: Bool { self != .globe }

    /// A hold is sent as an event, and macOS has no key code for F21 to F24.
    var canBeHeld: Bool { isDestination && !["f21", "f22", "f23", "f24"].contains(id) }
}

/// Why a remap is not applied, decided from the list alone.
enum KeyRemapIssue: String, Codable, Equatable, Sendable {
    /// The Hyper Key uses this key; Hyper's own remapper owns its mapping.
    case reservedByHyperKey
    /// An earlier remap already covers this key on the same keyboards.
    case duplicate
    /// Every key that could carry a tap or hold is already in use.
    case noFreeCarrier
}

/// What the remap list asks of each class of keyboard, one mapping per source key.
struct KeyRemapPlan: Equatable, Sendable {
    struct Target: Hashable, Sendable {
        let keyboards: KeyboardClass
        let source: UInt64

        /// The journal key, unique per class and source, so each owner restores only its own.
        var recoveryKey: String { "\(Self.recoveryPrefix)\(keyboards.rawValue).\(String(source, radix: 16))" }

        static let recoveryPrefix = "keyRemapRecovery."

        init(keyboards: KeyboardClass, source: UInt64) {
            self.keyboards = keyboards
            self.source = source
        }

        init?(recoveryKey: String) {
            guard recoveryKey.hasPrefix(Self.recoveryPrefix) else { return nil }
            let parts = recoveryKey.dropFirst(Self.recoveryPrefix.count).split(separator: ".")
            guard parts.count == 2, let keyboards = KeyboardClass(rawValue: String(parts[0])),
                let source = UInt64(parts[1], radix: 16)
            else { return nil }
            self.init(keyboards: keyboards, source: source)
        }
    }

    /// A target missing here has no mapping; an unchanged override removes its target.
    private(set) var mappings: [Target: HIDKeyMapping] = [:]
    /// By index in the remap list.
    private(set) var issues: [Int: KeyRemapIssue] = [:]
    /// Which remap each target came from, so a pane can report per remap.
    private(set) var owners: [Target: Int] = [:]
    /// By carrier usage: what the event tap turns each carrier into.
    private(set) var carriers: [UInt64: TapOrHoldKey] = [:]

    /// `shortcuts` holds the usages Tinycast's own hotkeys are bound to.
    init(_ remaps: [KeyRemap], reserved: Set<UInt64>, shortcuts: Set<UInt64> = []) {
        var seen: Set<[String]> = []
        for (index, remap) in remaps.enumerated() {
            if reserved.contains(remap.source.usage) {
                issues[index] = .reservedByHyperKey
            } else if !seen.insert([remap.keyboards.rawValue, remap.source.id]).inserted {
                issues[index] = .duplicate
            }
        }
        // All-keyboards remaps first, so a built-in or external one overwrites them.
        let ordered = remaps.indices.filter { issues[$0] == nil }
            .sorted {
                (remaps[$0].keyboards == .all ? 0 : 1, $0) < (remaps[$1].keyboards == .all ? 0 : 1, $1)
            }
        for index in ordered {
            let remap = remaps[index]
            for keyboards in remap.keyboards.classes {
                let target = Target(keyboards: keyboards, source: remap.source.usage)
                owners[target] = index
                mappings[target] = Self.plainMapping(from: remap.source, to: remap.destination)
            }
        }
        assignCarriers(remaps, avoiding: reserved.union(shortcuts))
    }

    private static func plainMapping(from source: RemapKey, to destination: RemapKey) -> HIDKeyMapping? {
        source == destination
            ? nil : HIDKeyMapping(source: source.usage, destination: destination.usage)
    }

    /// Only remaps that still own a keyboard class take a carrier, because there are few.
    private mutating func assignCarriers(_ remaps: [KeyRemap], avoiding avoided: Set<UInt64>) {
        var free = TapOrHoldKey.freeCarriers(remaps, avoiding: avoided)
        for index in Set(owners.values).sorted() {
            guard let hold = remaps[index].hold else { continue }
            let key = TapOrHoldKey(source: remaps[index].source, tap: remaps[index].destination, hold: hold)
            let shared = carriers.first { $0.value == key }?.key
            guard let carrier = shared ?? (free.isEmpty ? nil : free.removeFirst().usage) else {
                issues[index] = .noFreeCarrier
                for target in owners.keys where owners[target] == index {
                    owners[target] = nil
                    mappings[target] = nil
                }
                continue
            }
            carriers[carrier] = key
            for target in owners.keys where owners[target] == index {
                mappings[target] = HIDKeyMapping(source: key.source.usage, destination: carrier)
            }
        }
    }

    /// For when no event tap can see a carrier: every tap-or-hold key just sends its tap key.
    func sendingTapsOnly() -> KeyRemapPlan {
        var plan = self
        for (target, mapping) in mappings {
            guard let key = carriers[mapping.destination] else { continue }
            plan.mappings[target] = Self.plainMapping(from: key.source, to: key.tap)
        }
        return plan
    }
}

/// What the main app reports about remapping, mirrored into Settings' process.
struct KeyRemapReport: Codable, Equatable, Sendable {
    enum Status: Codable, Equatable, Sendable {
        case off
        case active
        /// Another Tinycast holds the remap lock, so this one writes nothing.
        case blocked(appName: String)
        /// No keyboard accepted a mapping it was asked to take.
        case unavailable
        /// Another user's session is in front.
        case paused
        case recording
    }

    var status: Status = .off
    /// By index in the remap list.
    var issues: [Int: KeyRemapIssue] = [:]
    /// By index: the connected keyboards that carry the remap now.
    var keyboards: [Int: [String]] = [:]
    /// By index: keyboards where another app has since sent the key elsewhere.
    var takenOver: [Int: [String]] = [:]
    /// Karabiner seizes the keyboards it manages, so a remap on them never reaches an app.
    var karabinerRunning = false
    var unconfirmed: Set<Int> = []
    var unverifiable: Set<Int> = []
    var needsReview: Bool { !unconfirmed.isEmpty || !unverifiable.isEmpty }
    var needsInputMonitoring = false
    /// Why holds do nothing now, while taps still work.
    var holdBlocker: TapOrHoldBlocker?
}

/// Spelled `{"from": "capsLock", "to": "escape", "hold": "leftControl", "keyboards": "all"}`.
extension KeyRemap: SettingsFileValue {
    init?(settingsJSON json: SettingsFileJSON) {
        var fields: [String: String] = [:]
        for name in ["from", "to", "keyboards"] {
            guard let value = json[name]?.string else { return nil }
            fields[name] = value
        }
        if let hold = json["hold"] {
            guard let value = hold.string else { return nil }
            fields["hold"] = value
        }
        self.init(fields: fields)
    }

    var settingsJSON: SettingsFileJSON {
        .object(
            ["from", "to", "hold", "keyboards"].compactMap { name in
                fields[name].map { SettingsFileJSON.Member(key: name, value: .string($0)) }
            })
    }
}
