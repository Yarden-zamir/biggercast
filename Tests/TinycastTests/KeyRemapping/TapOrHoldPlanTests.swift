import Carbon.HIToolbox
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TapOrHoldPlanTests {
    private static func key(_ id: String) -> RemapKey { RemapKey.named(id)! }

    private static func remap(
        _ source: String, _ tap: String, hold: String?, _ keyboards: KeyboardScope = .all
    ) -> KeyRemap {
        KeyRemap(source: key(source), destination: key(tap), hold: hold.map(key), keyboards: keyboards)
    }

    private static func carrier(
        _ plan: KeyRemapPlan, _ keyboards: KeyboardClass, _ source: String
    ) -> String? {
        plan.mappings[.init(keyboards: keyboards, source: key(source).usage)]
            .flatMap { RemapKey.withUsage($0.destination)?.id }
    }

    // MARK: Storage

    @Test func aHoldRoundTripsAndStaysOutOfAPlainRemap() {
        let remap = Self.remap("capsLock", "escape", hold: "leftControl", .external)
        #expect(KeyRemap(fields: remap.fields) == remap)
        #expect(KeyRemap(settingsJSON: remap.settingsJSON) == remap)
        #expect(remap.settingsJSON["hold"]?.string == "leftControl")
        #expect(Self.remap("capsLock", "escape", hold: nil).settingsJSON["hold"] == nil)
    }

    @Test func aFileWithoutAHoldStillLoads() {
        let fields = ["from": "capsLock", "to": "escape", "keyboards": "all"]
        #expect(KeyRemap(fields: fields) == Self.remap("capsLock", "escape", hold: nil))
        #expect(
            KeyRemap(settingsJSON: SettingsFileJSON(jsonObject: fields))
                == Self.remap("capsLock", "escape", hold: nil))
    }

    @Test(arguments: ["globe", "f24", "hyper"])
    func aKeyThatCannotBeHeldIsRejected(_ hold: String) {
        #expect(
            KeyRemap(fields: ["from": "capsLock", "to": "escape", "hold": hold, "keyboards": "all"]) == nil)
    }

    @Test func aHoldThatIsNotTextIsRejected() {
        let json: [String: Any] = ["from": "capsLock", "to": "escape", "hold": 1, "keyboards": "all"]
        #expect(KeyRemap(settingsJSON: SettingsFileJSON(jsonObject: json)) == nil)
    }

    @Test func aNewSourceKeepsTheHold() {
        let remap = Self.remap("space", "space", hold: "leftCommand")
        #expect(remap.withSource(Self.key("tab")) == Self.remap("tab", "tab", hold: "leftCommand"))
    }

    // MARK: Key codes

    @Test func everyKeyThatCanBeHeldHasAKeyCode() {
        for key in RemapKey.all where key.isDestination {
            #expect((key.virtualKeyCode != nil) == key.canBeHeld, "\(key.id)")
        }
    }

    @Test func carriersHaveKeyCodesOfTheirOwn() {
        #expect(TapOrHoldKey.carriers.count == 8)
        let taken = RemapKey.all.filter { !TapOrHoldKey.carriers.contains($0) }.map(\.virtualKeyCode)
        for carrier in TapOrHoldKey.carriers where carrier.id != "f13" {
            #expect(carrier.virtualKeyCode != nil && !taken.contains(carrier.virtualKeyCode))
        }
        #expect(Self.key("printScreen").virtualKeyCode == Self.key("f13").virtualKeyCode)
    }

    @Test func typingKeysAreLettersDigitsPunctuationAndSpace() {
        for id in ["a", "digit1", "slash", "grave", "section", "space"] { #expect(Self.key(id).isTypingKey) }
        for id in ["capsLock", "escape", "tab", "return", "f1", "leftShift", "left"] {
            #expect(!Self.key(id).isTypingKey)
        }
    }

    // MARK: Carriers

    @Test func oneRemapOnEveryKeyboardUsesOneCarrier() {
        let plan = KeyRemapPlan([Self.remap("capsLock", "escape", hold: "leftControl")], reserved: [])
        #expect(Self.carrier(plan, .builtIn, "capsLock") == "f20")
        #expect(Self.carrier(plan, .external, "capsLock") == "f20")
        #expect(plan.carriers.count == 1)
    }

    @Test func differentResultsPerKeyboardUseDifferentCarriers() {
        let plan = KeyRemapPlan(
            [
                Self.remap("capsLock", "escape", hold: "leftControl"),
                Self.remap("capsLock", "tab", hold: "leftCommand", .external)
            ], reserved: [])
        #expect(Self.carrier(plan, .builtIn, "capsLock") == "f20")
        #expect(Self.carrier(plan, .external, "capsLock") == "f19")
        #expect(plan.carriers[Self.key("f19").usage]?.tap.id == "tab")
    }

    @Test func aFullyOverriddenRemapTakesNoCarrier() {
        let plan = KeyRemapPlan(
            [
                Self.remap("capsLock", "escape", hold: "leftControl"),
                Self.remap("capsLock", "grave", hold: nil, .builtIn),
                Self.remap("capsLock", "tab", hold: nil, .external)
            ], reserved: [])
        #expect(plan.carriers.isEmpty)
    }

    /// Yarden's own remaps send F17 to F20 from the built-in keyboard.
    @Test func carriersAvoidRemapsShortcutsPrintScreenAndHyper() {
        let used = ["f17", "f18", "f19", "f20"].enumerated().map {
            Self.remap("digit\($0.offset + 1)", $0.element, hold: nil, .builtIn)
        }
        let dual = Self.remap("tab", "tab", hold: "leftControl", .external)
        #expect(Self.carrier(KeyRemapPlan(used + [dual], reserved: []), .external, "tab") == "f16")
        let f16 = Self.key("f16").usage
        #expect(
            Self.carrier(KeyRemapPlan(used + [dual], reserved: [], shortcuts: [f16]), .external, "tab")
                == "f13")
        let printScreen = Self.remap("digit5", "printScreen", hold: nil)
        #expect(
            Self.carrier(
                KeyRemapPlan(used + [printScreen, dual], reserved: [], shortcuts: [f16]), .external, "tab")
                == "f15")
        let withHyper = KeyRemapPlan(
            [dual], reserved: [RemapKey.capsLock.usage],
            shortcuts: [Self.key("f20").usage, Self.key("f19").usage])
        #expect(Self.carrier(withHyper, .external, "tab") == "f17")
    }

    @Test func aRemapWithoutAFreeCarrierIsReportedAndLeavesItsKeyAlone() {
        let sources = ["a", "b", "c", "d", "e", "f", "g", "h", "i"]
        let plan = KeyRemapPlan(sources.map { Self.remap($0, $0, hold: "leftShift") }, reserved: [])
        #expect(plan.issues == [8: .noFreeCarrier])
        #expect(plan.carriers.count == 8)
        #expect(Self.carrier(plan, .builtIn, "i") == nil)
        #expect(Self.carrier(plan, .builtIn, "h") != nil)
    }

    // MARK: Falling back

    @Test func withoutTheTapEachKeySendsItsTapKey() {
        let plan = KeyRemapPlan(
            [
                Self.remap("capsLock", "escape", hold: "leftControl"),
                Self.remap("space", "space", hold: "leftCommand"),
                Self.remap("tab", "grave", hold: nil)
            ], reserved: [])
        #expect(Self.carrier(plan, .builtIn, "space") != nil)
        let taps = plan.sendingTapsOnly()
        #expect(Self.carrier(taps, .builtIn, "capsLock") == "escape")
        #expect(Self.carrier(taps, .builtIn, "space") == nil)
        #expect(Self.carrier(taps, .builtIn, "tab") == "grave")
        #expect(taps.owners == plan.owners)
    }

    @Test func goingToTheTapKeyAndBackRestoresTheKeyboard() throws {
        let scratch = try ScratchDefaults("tap-or-hold")
        let hardware = FakeKeyboardHardware()
        let remapper = hardware.remapper(defaults: scratch.defaults)
        let plan = KeyRemapPlan([Self.remap("capsLock", "escape", hold: "leftControl")], reserved: [])
        let target = KeyRemapPlan.Target(keyboards: .builtIn, source: RemapKey.capsLock.usage)
        for step in [plan, plan.sendingTapsOnly(), plan] {
            let mapping = try #require(step.mappings[target])
            #expect(remapper.apply(mapping) == .changed)
            #expect(hardware.mappings[1] == [mapping])
        }
        #expect(remapper.apply(nil) == .changed)
        #expect(hardware.mappings[1] == [])
    }
}
