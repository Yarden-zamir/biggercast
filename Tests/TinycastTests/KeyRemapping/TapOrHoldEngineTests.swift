import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

/// Times are milliseconds since the first press. Outputs read as `escape+`, `k-` or `click [control]`.
struct TapOrHoldEngineTests {
    private static let caps = 1
    private static let space = 2
    private static let a = 3
    private static let tab = 4

    private static let routes: [Int: TapOrHoldKey] = [
        caps: key("capsLock", tap: "escape", hold: "leftControl"),
        space: key("space", tap: "space", hold: "leftCommand"),
        a: key("a", tap: "a", hold: "leftShift"),
        tab: key("tab", tap: "tab", hold: "f19")
    ]

    private static func key(_ source: String, tap: String, hold: String) -> TapOrHoldKey {
        TapOrHoldKey(
            source: RemapKey.named(source)!, tap: RemapKey.named(tap)!, hold: RemapKey.named(hold)!)
    }

    private struct Rig {
        var engine = TapOrHoldEngine<String>()

        init() { _ = engine.configure(TapOrHoldEngineTests.routes) }

        mutating func down(_ code: Int, _ ms: Double, flags: CGEventFlags = []) -> [String] {
            key(code, .down, "\(code)+", ms, flags)
        }

        mutating func up(_ code: Int, _ ms: Double, flags: CGEventFlags = []) -> [String] {
            key(code, .up, "\(code)-", ms, flags)
        }

        mutating func autorepeat(_ code: Int, _ ms: Double) -> [String] {
            key(code, .autorepeat, "\(code)=", ms, [])
        }

        mutating func pointer(_ kind: TapOrHoldEngine<String>.Kind, _ name: String, _ ms: Double) -> [String]
        {
            show(engine.handle(.init(kind: kind, flags: 0, time: ms / 1000, event: name)))
        }

        mutating func wait(until ms: Double) -> [String] { show(engine.expire(at: ms / 1000)) }

        mutating func reset() -> [String] { show(engine.reset()) }

        private mutating func key(
            _ code: Int, _ phase: TapOrHoldEngine<String>.KeyPhase, _ name: String, _ ms: Double,
            _ flags: CGEventFlags
        ) -> [String] {
            show(
                engine.handle(
                    .init(kind: .key(code, phase), flags: flags.rawValue, time: ms / 1000, event: name)))
        }

        private func show(_ outputs: [TapOrHoldEngine<String>.Output]) -> [String] {
            outputs.map { output in
                switch output {
                case .forward(let event, let flags): event + Self.names(flags)
                case .send(let key, let phase, let flags):
                    key.id + (phase == .down ? "+" : phase == .up ? "-" : "=") + Self.names(flags)
                }
            }
        }

        private static func names(_ flags: UInt64) -> String {
            let flags = CGEventFlags(rawValue: flags)
            let names: [(CGEventFlags, String)] = [
                (.maskControl, "control"), (.maskShift, "shift"), (.maskCommand, "command"),
                (.maskSecondaryFn, "fn")
            ]
            let held = names.filter { flags.contains($0.0) }.map(\.1)
            return held.isEmpty ? "" : " [\(held.joined(separator: " "))]"
        }
    }

    private static let k = 40
    private static let j = 41

    // MARK: Tap and hold

    @Test(arguments: [(1, "escape"), (2, "space")])
    func aQuickReleaseIsATap(_ code: Int, _ name: String) {
        var rig = Rig()
        #expect(rig.down(code, 0) == [])
        #expect(rig.up(code, 199) == ["\(name)+", "\(name)-"])
    }

    @Test func holdingPastTheTermSendsTheHoldUntilRelease() {
        var rig = Rig()
        #expect(rig.down(Self.caps, 0) == [])
        #expect(rig.engine.deadline == 0.2)
        #expect(rig.wait(until: 199) == [])
        #expect(rig.wait(until: 200) == ["leftControl+ [control]"])
        #expect(rig.engine.deadline == nil)
        #expect(rig.autorepeat(Self.caps, 500) == [])
        #expect(rig.up(Self.caps, 900) == ["leftControl-"])
    }

    /// The release can reach the tap before its timer fires.
    @Test func aLateReleaseIsAHoldEvenWithoutTheTimer() {
        var rig = Rig()
        _ = rig.down(Self.caps, 0)
        #expect(rig.up(Self.caps, 300) == ["leftControl+ [control]", "leftControl-"])
    }

    @Test func aHeldPlainKeyGoesDownAndUpOnce() {
        var rig = Rig()
        _ = rig.down(Self.tab, 0)
        #expect(rig.wait(until: 200) == ["f19+"])
        #expect(rig.autorepeat(Self.tab, 400) == [])
        #expect(rig.down(Self.k, 450) == ["40+"])
        #expect(rig.up(Self.tab, 500) == ["f19-"])
    }

    @Test func tapThenHoldRepeatsTheTapKey() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        _ = rig.up(Self.space, 50)
        #expect(rig.down(Self.space, 200) == ["space+"])
        #expect(rig.wait(until: 900) == [])
        #expect(rig.autorepeat(Self.space, 901) == ["space="])
        #expect(rig.up(Self.space, 950) == ["space-"])
    }

    @Test func aSecondPressAfterTheTermOrAnotherKeyStartsOver() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        _ = rig.up(Self.space, 50)
        #expect(rig.down(Self.space, 251) == [])
        _ = rig.up(Self.space, 300)
        _ = rig.down(Self.k, 320)
        _ = rig.up(Self.k, 340)
        #expect(rig.down(Self.space, 360) == [])
    }

    // MARK: Another key

    @Test func aKeyPressedWithANonTypingKeyMakesItAHoldAtOnce() {
        var rig = Rig()
        _ = rig.down(Self.caps, 0)
        #expect(rig.down(Self.k, 20) == ["leftControl+ [control]", "40+ [control]"])
        #expect(rig.up(Self.k, 40) == ["40- [control]"])
        #expect(rig.up(Self.caps, 60) == ["leftControl-"])
        #expect(rig.down(Self.k, 80) == ["40+"])
    }

    @Test func releasingAnEarlierKeyDecidesNothing() {
        var rig = Rig()
        _ = rig.down(Self.k, 0)
        _ = rig.down(Self.caps, 20)
        #expect(rig.up(Self.k, 40) == ["40-"])
        #expect(rig.up(Self.caps, 60) == ["escape+", "escape-"])
    }

    @Test func rollingOverATypingKeyNeverMakesAChord() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        #expect(rig.down(Self.k, 60) == [])
        #expect(rig.down(Self.j, 90) == [])
        #expect(rig.up(Self.space, 110) == ["space+", "space-", "40+", "41+"])
        #expect(rig.up(Self.k, 130) == ["40-"])
    }

    /// The overlap can outlast the term, so time alone must not decide while a key waits.
    @Test func aSlowRollIsStillTyping() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        _ = rig.down(Self.k, 180)
        #expect(rig.engine.deadline == nil)
        #expect(rig.wait(until: 260) == [])
        #expect(rig.up(Self.space, 270) == ["space+", "space-", "40+"])
    }

    @Test func aKeyPressedAndReleasedInsideATypingKeyIsAChord() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        _ = rig.down(Self.k, 40)
        #expect(rig.up(Self.k, 80) == ["leftCommand+ [command]", "40+ [command]", "40- [command]"])
        #expect(rig.up(Self.space, 100) == ["leftCommand-"])
    }

    @Test func releasingAnEarlierKeyInsideATypingKeyKeepsItATap() {
        var rig = Rig()
        _ = rig.down(Self.k, 0)
        _ = rig.down(Self.space, 20)
        #expect(rig.up(Self.k, 40) == [])
        #expect(rig.engine.deadline == 0.22)
        #expect(rig.up(Self.space, 60) == ["space+", "space-", "40-"])
    }

    @Test func rollingTwoTapOrHoldTypingKeysTypesBoth() {
        var rig = Rig()
        _ = rig.down(Self.a, 0)
        #expect(rig.down(Self.space, 50) == [])
        #expect(rig.up(Self.a, 80) == ["a+", "a-"])
        #expect(rig.up(Self.space, 120) == ["space+", "space-"])
    }

    @Test func aTapOrHoldKeyInsideAnotherCarriesItsModifier() {
        var rig = Rig()
        _ = rig.down(Self.a, 0)
        _ = rig.down(Self.space, 50)
        #expect(rig.up(Self.space, 90) == ["leftShift+ [shift]", "space+ [shift]", "space- [shift]"])
    }

    @Test func aPhysicalShiftReachesTheTapEvenWhenReleasedFirst() {
        var rig = Rig()
        _ = rig.down(kVK_Shift, 0, flags: .maskShift)
        _ = rig.down(Self.a, 20, flags: [.maskShift, .maskSecondaryFn])
        #expect(rig.up(kVK_Shift, 40) == [])
        #expect(rig.up(Self.a, 60) == ["a+ [shift]", "a- [shift]", "56-"])
    }

    // MARK: Pointer

    @Test func aClickHoldsAndCarriesTheModifierThroughTheDrag() {
        for (code, down, flag) in [
            (Self.caps, "leftControl+ [control]", "control"),
            (Self.space, "leftCommand+ [command]", "command")
        ] {
            var rig = Rig()
            _ = rig.down(code, 0)
            #expect(rig.pointer(.click, "click", 30) == [down, "click [\(flag)]"])
            #expect(rig.pointer(.pointer, "drag", 40) == ["drag [\(flag)]"])
            #expect(rig.pointer(.pointer, "scroll", 50) == ["scroll [\(flag)]"])
        }
    }

    /// A trackpad keeps scrolling after the fingers lift.
    @Test func aScrollDoesNotTurnATapIntoAHold() {
        var rig = Rig()
        _ = rig.down(Self.caps, 0)
        #expect(rig.pointer(.pointer, "scroll", 30) == ["scroll"])
        #expect(rig.up(Self.caps, 60) == ["escape+", "escape-"])
    }

    // MARK: Nothing stays stuck

    @Test func resetReleasesAHoldOnceAndIgnoresItsLateRelease() {
        var rig = Rig()
        _ = rig.down(Self.caps, 0)
        _ = rig.wait(until: 200)
        #expect(rig.reset() == ["leftControl-"])
        #expect(rig.reset() == [])
        #expect(rig.autorepeat(Self.caps, 300) == [])
        #expect(rig.up(Self.caps, 400) == [])
        #expect(rig.down(Self.k, 500) == ["40+"])
    }

    @Test func resetReleasesARepeatingTapKey() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        _ = rig.up(Self.space, 50)
        _ = rig.down(Self.space, 100)
        #expect(rig.reset() == ["space-"])
    }

    @Test func resetTypesEverythingThatWasWaiting() {
        var rig = Rig()
        _ = rig.down(Self.space, 0)
        _ = rig.down(Self.k, 40)
        #expect(rig.reset() == ["space+", "space-", "40+"])
        #expect(rig.engine.deadline == nil)
    }

    @Test func aMissedReleaseEndsWithTheNextPress() {
        var rig = Rig()
        _ = rig.down(Self.caps, 0)
        _ = rig.wait(until: 200)
        #expect(rig.down(Self.caps, 5000) == ["leftControl-"])
        #expect(rig.up(Self.caps, 5050) == ["escape+", "escape-"])
    }

    @Test func onlyChangedRoutesEndAHold() {
        var rig = Rig()
        _ = rig.down(Self.caps, 0)
        _ = rig.wait(until: 200)
        #expect(rig.engine.configure(Self.routes).isEmpty)
        #expect(rig.engine.configure([:]).count == 1)
        #expect(rig.up(Self.caps, 400) == ["1-"])
    }

    /// Random typing on every key: each sent press ends in one release and nothing stays held.
    @Test(arguments: 0..<200)
    func everyPressIsReleased(_ seed: UInt64) {
        var random = SplitMix(state: seed)
        var rig = Rig()
        let codes = [Self.caps, Self.space, Self.a, Self.tab, Self.k, Self.j]
        var physical: Set<Int> = []
        var down: Set<String> = []
        var ms = 0.0
        func apply(_ outputs: [String]) {
            for output in outputs {
                let token = output.split(separator: " ")[0]
                let key = String(token.dropLast())
                if token.last == "+" { #expect(down.insert(key).inserted, "\(key) went down twice") }
                if token.last == "-" { #expect(down.remove(key) != nil, "\(key) went up twice") }
            }
        }
        for _ in 0..<200 {
            ms += Double.random(in: 1...260, using: &random)
            let code = codes.randomElement(using: &random)!
            if physical.remove(code) != nil {
                apply(rig.up(code, ms))
            } else {
                physical.insert(code)
                apply(rig.down(code, ms))
            }
        }
        for code in physical.sorted() {
            ms += 30
            apply(rig.up(code, ms))
        }
        #expect(down.isEmpty)
        #expect(rig.reset() == [])
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
