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
    var keyboards: KeyboardScope

    var isUnchanged: Bool { source == destination }

    /// An Unchanged remap stays Unchanged, so picking a source never remaps the old key by accident.
    func withSource(_ source: RemapKey) -> KeyRemap {
        KeyRemap(
            source: source, destination: isUnchanged && source.isDestination ? source : destination,
            keyboards: keyboards)
    }

    init(source: RemapKey, destination: RemapKey, keyboards: KeyboardScope = .all) {
        self.source = source
        self.destination = destination
        self.keyboards = keyboards
    }

    /// Nil for a key this build does not list, so a typo or a newer build's key is dropped.
    init?(fields: [String: String]) {
        guard let source = fields["from"].flatMap(RemapKey.named),
            let destination = fields["to"].flatMap(RemapKey.named),
            destination.isDestination,
            let keyboards = fields["keyboards"].flatMap(KeyboardScope.init)
        else { return nil }
        self.init(source: source, destination: destination, keyboards: keyboards)
    }

    var fields: [String: String] {
        ["from": source.id, "to": destination.id, "keyboards": keyboards.rawValue]
    }
}

extension RemapKey {
    /// Globe is offered only as a source, the one direction macOS honours.
    var isDestination: Bool { self != .globe }
}

/// Why a remap is not applied, decided from the list alone.
enum KeyRemapIssue: String, Codable, Equatable, Sendable {
    /// The Hyper Key uses this key; Hyper's own remapper owns its mapping.
    case reservedByHyperKey
    /// An earlier remap already covers this key on the same keyboards.
    case duplicate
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

    init(_ remaps: [KeyRemap], reserved: Set<UInt64>) {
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
                mappings[target] =
                    remap.isUnchanged
                    ? nil : HIDKeyMapping(source: remap.source.usage, destination: remap.destination.usage)
            }
        }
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
}

/// Spelled `{"from": "capsLock", "to": "grave", "keyboards": "all"}` in settings.json.
extension KeyRemap: SettingsFileValue {
    init?(settingsJSON json: SettingsFileJSON) {
        var fields: [String: String] = [:]
        for name in ["from", "to", "keyboards"] {
            guard let value = json[name]?.string else { return nil }
            fields[name] = value
        }
        self.init(fields: fields)
    }

    var settingsJSON: SettingsFileJSON {
        .object([
            "from": .string(source.id), "to": .string(destination.id),
            "keyboards": .string(keyboards.rawValue)
        ])
    }
}
