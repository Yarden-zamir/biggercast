import Testing

@testable import Tinycast

struct PressCounterTests {
    private static let single = PressStyle(taps: 1)
    private static let double = PressStyle(taps: 2)
    private static let triple = PressStyle(taps: 3)
    private static let hold = PressStyle(taps: 1, holds: true)
    private static let tapThenHold = PressStyle(taps: 2, holds: true)

    /// Presses and releases `taps` times, 0.1 s apart, and returns every style that fired.
    private static func tap(_ counter: inout PressCounter, times: Int, from start: Double = 0) -> [PressStyle]
    {
        var fired: [PressStyle] = []
        for tap in 0..<times {
            let down = start + Double(tap) * 0.1
            if case .fire(let style) = counter.press(at: down) { fired.append(style) }
            if case .fire(let style) = counter.release(at: down + 0.05) { fired.append(style) }
        }
        return fired
    }

    @Test func aPlainPressFiresOnTheKeyDown() {
        var counter = PressCounter(styles: [Self.single], firesOnPress: true)
        #expect(counter.press(at: 0) == .fire(Self.single))
        #expect(counter.release(at: 0.1) == .none)
    }

    @Test func aModifierFiresOnlyOnItsRelease() {
        var counter = PressCounter(styles: [Self.single], firesOnPress: false)
        #expect(counter.press(at: 0) == .none)
        #expect(counter.release(at: 0.1) == .fire(Self.single))
    }

    @Test(arguments: [2, 3, 5, PressStyle.maxTaps])
    func onlyTheBoundNumberOfPressesFires(_ taps: Int) {
        let style = PressStyle(taps: taps)
        var counter = PressCounter(styles: [style], firesOnPress: true)
        #expect(Self.tap(&counter, times: taps) == [style])
        counter.reset()
        #expect(Self.tap(&counter, times: taps - 1, from: 10).isEmpty)
        #expect(counter.timeout(at: 20) == .none)
    }

    @Test func fewerPressesWaitForThePauseThatEndsTheCount() {
        var counter = PressCounter(styles: [Self.single, Self.triple], firesOnPress: true)
        #expect(Self.tap(&counter, times: 1).isEmpty)
        #expect(counter.timeout(at: 0.2) == .none, "a third press may still come")
        #expect(counter.timeout(at: 0.4) == .fire(Self.single))
        #expect(Self.tap(&counter, times: 3, from: 5) == [Self.triple])
    }

    @Test func twoPressesDoNotCountAsOneWhenOnlyOneAndThreeAreBound() {
        var counter = PressCounter(styles: [Self.single, Self.triple], firesOnPress: true)
        #expect(Self.tap(&counter, times: 2).isEmpty)
        #expect(counter.timeout(at: 1) == .none)
    }

    @Test func aHoldFiresWhileTheKeyIsDownAndOnlyOnce() {
        var counter = PressCounter(styles: [Self.single, Self.hold], firesOnPress: true)
        #expect(counter.press(at: 0) == .wait(until: PressCounter.holdDelay))
        #expect(counter.timeout(at: PressCounter.holdDelay) == .fire(Self.hold))
        #expect(counter.release(at: 1) == .none)
        #expect(counter.press(at: 2) == .wait(until: 2 + PressCounter.holdDelay))
        #expect(counter.release(at: 2.1) == .fire(Self.single))
        #expect(counter.timeout(at: 3) == .none, "a timer that lost the race does nothing")
    }

    @Test func aTapThenAHoldDiffersFromBothADoublePressAndAHold() {
        var counter = PressCounter(styles: [Self.hold, Self.double, Self.tapThenHold], firesOnPress: true)
        #expect(Self.tap(&counter, times: 1).isEmpty)
        _ = counter.press(at: 0.1)
        #expect(counter.timeout(at: 0.1 + PressCounter.holdDelay) == .fire(Self.tapThenHold))
        #expect(Self.tap(&counter, times: 2, from: 5) == [Self.double])
    }

    @Test func aLateReleaseStillCountsAsAHold() {
        var counter = PressCounter(styles: [Self.single, Self.hold], firesOnPress: true)
        _ = counter.press(at: 0)
        #expect(counter.release(at: 2) == .fire(Self.hold))
    }

    @Test func aSlowSecondPressStartsANewCount() {
        var counter = PressCounter(styles: [Self.double], firesOnPress: true)
        #expect(Self.tap(&counter, times: 1).isEmpty)
        #expect(Self.tap(&counter, times: 1, from: 1).isEmpty)
        #expect(Self.tap(&counter, times: 1, from: 1.1) == [Self.double])
    }

    @Test func aPressWhoseReleaseWasLostStartsOver() {
        var counter = PressCounter(styles: [Self.double], firesOnPress: true)
        _ = counter.press(at: 0)
        #expect(counter.press(at: 0.1) == .none)
        _ = counter.release(at: 0.15)
        #expect(counter.press(at: 0.2) == .fire(Self.double))
    }

    @Test func aCancelledGestureNeverFires() {
        var counter = PressCounter(styles: [Self.single, Self.hold], firesOnPress: false)
        _ = counter.press(at: 0)
        counter.reset()
        #expect(counter.timeout(at: 1) == .none)
        #expect(counter.release(at: 1.1) == .none)
    }
}
