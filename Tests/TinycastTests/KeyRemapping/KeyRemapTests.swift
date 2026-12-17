import Carbon.HIToolbox
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct KeyRemapTests {
    @Test func recorderUsesPhysicalPositionsAndSidedModifiers() {
        let cases: [Int: String] = [
            kVK_ISO_Section: "section", kVK_ANSI_Grave: "grave", kVK_CapsLock: "capsLock",
            kVK_Command: "leftCommand", kVK_RightCommand: "rightCommand",
            kVK_Control: "leftControl", kVK_RightControl: "rightControl",
            kVK_Option: "leftOption", kVK_RightOption: "rightOption",
            kVK_Shift: "leftShift", kVK_RightShift: "rightShift", kVK_Function: "globe",
            kVK_ANSI_1: "digit1", kVK_ANSI_A: "a", kVK_F17: "f17", kVK_F20: "f20"
        ]
        for (code, name) in cases { #expect(RemapKey.recorded(code)?.id == name) }
        #expect(RemapKey.recorded(-1) == nil)
        let physical = Set((0..<128).compactMap { RemapKey.recorded($0)?.id })
        #expect(
            Set(RemapKey.all.map(\.id)).subtracting(physical) == [
                "printScreen", "application", "f21", "f22", "f23", "f24"
            ])
    }

    @Test func filterReadbackDistinguishesRejectedAndUnavailableMappings() {
        func record(_ id: Int, _ entries: [[String: UInt64]]) -> [String: Any] {
            [
                "IORegistryEntryID": id,
                "ServiceFilterDebug": [
                    ["plugin": ["Class": "IOHIDKeyboardFilter", "UserKeyMapping": entries]]
                ]
            ]
        }
        let records = [
            record(1, [["Src": RemapKey.capsLock.usage, "Dst": RemapKey.grave.usage]]),
            record(2, []), record(3, [["Dst": 1]])
        ]
        let active = HIDEventSystem.filterMappings(from: records)
        #expect(active[1] == [Self.mapping(.capsLock, .grave)])
        #expect(active[1]?.contains(Self.mapping(.section, Self.f17)) == false)
        #expect(active[2] == [])
        #expect(active[3] == nil)
    }

    private static let leftCommand = RemapKey.named("leftCommand")!
    private static let leftOption = RemapKey.named("leftOption")!
    private static let f17 = RemapKey.named("f17")!

    private static func target(_ keyboards: KeyboardClass, _ key: RemapKey) -> KeyRemapPlan.Target {
        KeyRemapPlan.Target(keyboards: keyboards, source: key.usage)
    }

    private static func mapping(_ source: RemapKey, _ destination: RemapKey) -> HIDKeyMapping {
        HIDKeyMapping(source: source.usage, destination: destination.usage)
    }

    // MARK: Catalog

    @Test(
        arguments: [
            ("capsLock", 0x7_0000_0039), ("grave", 0x7_0000_0035), ("section", 0x7_0000_0064),
            ("f17", 0x7_0000_006C), ("f18", 0x7_0000_006D), ("f19", 0x7_0000_006E), ("f20", 0x7_0000_006F),
            ("leftControl", 0x7_0000_00E0), ("leftOption", 0x7_0000_00E2), ("leftCommand", 0x7_0000_00E3),
            ("rightControl", 0x7_0000_00E4), ("rightOption", 0x7_0000_00E6), ("rightCommand", 0x7_0000_00E7),
            ("printScreen", 0x7_0000_0046), ("globe", 0xFF_0000_0003)
        ] as [(String, UInt64)])
    func theRequestedKeysCarryTheirHIDUsages(_ id: String, _ usage: UInt64) {
        #expect(RemapKey.named(id)?.usage == usage)
        #expect(RemapKey.withUsage(usage)?.id == id)
    }

    @Test func f18MatchesTheHyperKeysOwnUsage() {
        #expect(RemapKey.named("f18")?.usage == HIDKeyMapping.f18)
        #expect(RemapKey.capsLock.usage == HIDKeyMapping.capsLock)
    }

    @Test(arguments: HyperKeyPhysicalKey.allCases.filter { $0 != .none })
    func everyHyperKeyHasACatalogKey(_ key: HyperKeyPhysicalKey) {
        #expect(key.remapKey != nil)
    }

    @Test func globeIsASourceOnly() {
        #expect(!RemapKey.globe.isDestination)
        #expect(KeyRemap(fields: ["from": "f17", "to": "globe", "keyboards": "all"]) == nil)
        #expect(KeyRemap(fields: ["from": "globe", "to": "leftCommand", "keyboards": "external"]) != nil)
    }

    @Test func anUnchangedRemapStaysUnchangedWhenItsSourceChanges() {
        let unchanged = KeyRemap(source: .capsLock, destination: .capsLock, keyboards: .external)
        #expect(
            unchanged.withSource(Self.f17)
                == KeyRemap(source: Self.f17, destination: Self.f17, keyboards: .external))
        let remap = KeyRemap(source: .capsLock, destination: .grave)
        #expect(remap.withSource(Self.f17).destination == .grave)
    }

    // MARK: Storage

    @Test func fieldsRoundTripAndRejectUnknownKeys() {
        let remap = KeyRemap(source: .capsLock, destination: .grave, keyboards: .builtIn)
        #expect(KeyRemap(fields: remap.fields) == remap)
        #expect(KeyRemap(fields: ["from": "capsLock", "to": "hyper", "keyboards": "all"]) == nil)
        #expect(KeyRemap(fields: ["from": "capsLock", "to": "grave", "keyboards": "usb"]) == nil)
    }

    @Test func settingsFileSpellsAndReadsARemap() {
        let remap = KeyRemap(source: .section, destination: Self.f17, keyboards: .all)
        let json = remap.settingsJSON
        #expect(json["from"]?.string == "section")
        #expect(json["to"]?.string == "f17")
        #expect(KeyRemap(settingsJSON: json) == remap)
        #expect(KeyRemap(settingsJSON: .object(["from": "section", "to": "f17"])) == nil)
    }

    @Test func recoveryKeysRoundTripPerClassAndSource() {
        let target = Self.target(.external, .capsLock)
        #expect(KeyRemapPlan.Target(recoveryKey: target.recoveryKey) == target)
        #expect(target.recoveryKey != Self.target(.builtIn, .capsLock).recoveryKey)
        #expect(KeyRemapPlan.Target(recoveryKey: "hyperKeyKeyboardMappings") == nil)
    }

    // MARK: Plan

    @Test func anAllKeyboardsRemapCoversBothClasses() {
        let plan = KeyRemapPlan([KeyRemap(source: .capsLock, destination: .grave)], reserved: [])
        #expect(plan.mappings[Self.target(.builtIn, .capsLock)] == Self.mapping(.capsLock, .grave))
        #expect(plan.mappings[Self.target(.external, .capsLock)] == Self.mapping(.capsLock, .grave))
    }

    @Test func aClassRemapOverridesTheAllKeyboardsOneWhicheverComesFirst() {
        let plan = KeyRemapPlan(
            [
                KeyRemap(source: Self.leftCommand, destination: Self.leftOption, keyboards: .external),
                KeyRemap(source: Self.leftCommand, destination: .grave)
            ], reserved: [])
        #expect(
            plan.mappings[Self.target(.external, Self.leftCommand)]
                == Self.mapping(Self.leftCommand, Self.leftOption))
        #expect(
            plan.mappings[Self.target(.builtIn, Self.leftCommand)] == Self.mapping(Self.leftCommand, .grave))
        #expect(plan.owners[Self.target(.external, Self.leftCommand)] == 0)
        #expect(plan.issues.isEmpty)
    }

    @Test func anUnchangedOverrideKeepsTheKeyOnThatClass() {
        let plan = KeyRemapPlan(
            [
                KeyRemap(source: Self.leftOption, destination: Self.leftCommand),
                KeyRemap(source: Self.leftOption, destination: Self.leftOption, keyboards: .external)
            ], reserved: [])
        #expect(plan.mappings[Self.target(.external, Self.leftOption)] == nil)
        #expect(plan.mappings[Self.target(.builtIn, Self.leftOption)] != nil)
    }

    @Test func aRepeatedKeyOnTheSameKeyboardsIsReportedAndSkipped() {
        let plan = KeyRemapPlan(
            [
                KeyRemap(source: .capsLock, destination: .grave),
                KeyRemap(source: .capsLock, destination: Self.f17)
            ],
            reserved: [])
        #expect(plan.issues == [1: .duplicate])
        #expect(plan.mappings[Self.target(.builtIn, .capsLock)] == Self.mapping(.capsLock, .grave))
    }

    @Test func theHyperKeysOwnKeyIsNeverMapped() {
        let plan = KeyRemapPlan(
            [
                KeyRemap(source: .capsLock, destination: .grave),
                KeyRemap(source: .section, destination: Self.f17)
            ],
            reserved: [RemapKey.capsLock.usage])
        #expect(plan.issues == [0: .reservedByHyperKey])
        #expect(plan.mappings.keys.allSatisfy { $0.source == RemapKey.section.usage })
    }

    // MARK: Remapper per class

    @Test func aClassRemapperWritesOnlyItsKeyboardsAndKeepsOtherOwnersMappings() throws {
        let scratch = try ScratchDefaults("key-remap")
        let hardware = FakeKeyboardHardware()
        hardware.connect(2)
        let hyper = hardware.remapper(defaults: scratch.defaults)
        let builtIn = Self.remapper(on: hardware, defaults: scratch.defaults, only: 1)
        #expect(hyper.apply(HIDKeyMapping.capsLockToF18) == .changed)
        let swap = Self.mapping(.section, Self.f17)
        #expect(builtIn.apply(swap) == .changed)
        #expect(hardware.mappings[1] == [HIDKeyMapping.capsLockToF18, swap])
        #expect(hardware.mappings[2] == [HIDKeyMapping.capsLockToF18])

        #expect(builtIn.apply(nil) == .changed)
        #expect(hardware.mappings[1] == [HIDKeyMapping.capsLockToF18])
        #expect(scratch.defaults.object(forKey: "key-remap-test") == nil)
        #expect(
            scratch.defaults.data(forKey: KeyboardRemapper<FakeKeyboardHardware.Client>.hyperKeyRecoveryKey)
                != nil)
    }

    @Test func aFailureOnTheIncludedKeyboardIsNotHiddenByAnExcludedOne() throws {
        let scratch = try ScratchDefaults("key-remap")
        let hardware = FakeKeyboardHardware()
        hardware.connect(2)
        hardware.rejected = [1]
        let builtIn = Self.remapper(on: hardware, defaults: scratch.defaults, only: 1)
        #expect(builtIn.apply(Self.mapping(.capsLock, .grave)) == .failed)
        #expect(hardware.mappings[2] == nil)
    }

    @Test func aReconnectedKeyboardOutsideTheClassIsLeftAlone() throws {
        let scratch = try ScratchDefaults("key-remap")
        let hardware = FakeKeyboardHardware()
        let builtIn = Self.remapper(on: hardware, defaults: scratch.defaults, only: 1)
        builtIn.apply(Self.mapping(.capsLock, .grave))
        hardware.connect(2)
        #expect(hardware.mappings[2] == nil)
        #expect(builtIn.remappedKeyboardNames == ["Built-in"])
    }

    /// The order `AppCore` wires: remaps step aside before Hyper writes and return after it restores.
    @Test func handingCapsLockToHyperAndBackLeavesNothingBehind() throws {
        let scratch = try ScratchDefaults("key-remap")
        let hardware = FakeKeyboardHardware()
        let hyper = hardware.remapper(defaults: scratch.defaults)
        let remaps = Self.remapper(on: hardware, defaults: scratch.defaults, only: 1)
        let toGrave = Self.mapping(.capsLock, .grave)
        remaps.apply(toGrave)

        remaps.apply(nil)
        hyper.apply(HIDKeyMapping.capsLockToF18)
        #expect(hardware.mappings[1] == [HIDKeyMapping.capsLockToF18])

        hyper.apply(nil)
        remaps.apply(toGrave)
        #expect(hardware.mappings[1] == [toGrave])
        remaps.apply(nil)
        #expect(hardware.mappings[1] == [])
    }

    @Test func aJournalFromAnotherBootIsDropped() throws {
        let scratch = try ScratchDefaults("key-remap")
        let stale = #"{"bootSessionID":"another-boot","keyboards":{}}"#
        scratch.defaults.set(Data(stale.utf8), forKey: "key-remap-test")
        _ = Self.remapper(on: FakeKeyboardHardware(), defaults: scratch.defaults, only: 1)
        #expect(scratch.defaults.object(forKey: "key-remap-test") == nil)
    }

    private static func remapper(
        on hardware: FakeKeyboardHardware, defaults: UserDefaults, only registryID: UInt64
    ) -> KeyboardRemapper<FakeKeyboardHardware.Client> {
        KeyboardRemapper(
            defaults: defaults, recoveryKey: "key-remap-test", includes: { $0.registryID == registryID }
        ) { FakeKeyboardHardware.Client(hardware: hardware) }
    }
}
