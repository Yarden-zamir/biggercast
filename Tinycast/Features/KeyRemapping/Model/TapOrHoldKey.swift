import CoreGraphics
import Foundation

/// One physical key that sends `tap` when pressed briefly and `hold` while held.
struct TapOrHoldKey: Hashable, Sendable {
    let source: RemapKey
    let tap: RemapKey
    let hold: RemapKey

    /// Only F13 to F20 have key codes no ordinary key uses. F14 and F15 can dim the display.
    static let carriers = ["f20", "f19", "f18", "f17", "f16", "f13", "f15", "f14"]
        .compactMap(RemapKey.named)

    /// The tap sees only key codes, so a carrier must be unused on every keyboard.
    static func freeCarriers(_ remaps: [KeyRemap], avoiding avoided: Set<UInt64>) -> [RemapKey] {
        var used = Set(remaps.flatMap { [$0.source.id, $0.destination.id, $0.hold?.id].compactMap { $0 } })
        // macOS gives Print Screen the key code of F13.
        if used.contains("printScreen") { used.insert("f13") }
        // The Hyper Key turns Caps Lock into F18.
        if avoided.contains(RemapKey.capsLock.usage) { used.insert("f18") }
        return carriers.filter { !used.contains($0.id) && !avoided.contains($0.usage) }
    }
}

/// Why a tap-or-hold key only taps for now.
enum TapOrHoldBlocker: String, Codable, Sendable {
    case needsAccessibility
    case secureInput
    /// The Mac is asleep or locked.
    case paused
}

extension RemapKey {
    /// The generic and left or right flags an event carries while this modifier is down.
    var modifierFlags: UInt64 {
        guard let modifier = ModifierKey(rawValue: id), let key = HyperKeyPhysicalKey(rawValue: id),
            let flag = key.ownFlag
        else { return 0 }
        return flag.rawValue | modifier.deviceMask
    }
}
