import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// Drives the real tap callback with unposted events and collects what it would post.
struct TapOrHoldTapTests {
    @Test func aTapPostsTheTapKeyWithoutTheCarriersFnFlag() throws {
        let rig = Rig()
        #expect(try rig.key(kVK_F20, down: true, flags: .maskSecondaryFn) == nil)
        #expect(try rig.key(kVK_F20, down: false, flags: .maskSecondaryFn) == nil)
        #expect(rig.posted == ["53 down", "53 up"])
        #expect(rig.postedFlags.allSatisfy { $0.isEmpty })
    }

    @Test func aHeldModifierPostsFlagsChangedAndReachesKeysAndClicks() throws {
        let rig = Rig()
        _ = try rig.key(kVK_F20, down: true)
        rig.advance(0.2)
        rig.tap.timerFired()
        #expect(rig.posted == ["59 flags"])
        let control: CGEventFlags = [.maskControl, CGEventFlags(rawValue: ModifierKey.leftControl.deviceMask)]
        #expect(rig.postedFlags == [control])
        rig.returnPosted()

        let k = try #require(try rig.key(kVK_ANSI_K, down: true))
        #expect(k.flags.contains(control))
        for type in [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown] {
            let event = try #require(rig.tap.handle(type, try Self.mouse(type), proxy: nil))
            #expect(event.flags.contains(control))
        }
        let scroll = try #require(
            CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        #expect(rig.tap.handle(.scrollWheel, scroll, proxy: nil)?.flags.contains(control) == true)

        #expect(try rig.key(kVK_F20, down: false) == nil)
        #expect(rig.posted == ["59 flags", "59 flags"])
        #expect(rig.postedFlags.last == [])
        rig.returnPosted()
        #expect(try rig.key(kVK_ANSI_K, down: false)?.flags.contains(.maskControl) == false)
    }

    @Test func aRollPostsTheTapThenTheWaitingKey() throws {
        let rig = Rig()
        _ = try rig.key(kVK_F19, down: true)
        #expect(try rig.key(kVK_ANSI_K, down: true) == nil)
        #expect(rig.posted.isEmpty)
        #expect(try rig.key(kVK_F19, down: false) == nil)
        #expect(rig.posted == ["49 down", "49 up", "40 down"])
    }

    @Test func aPhysicalModifierPressMakesAHold() throws {
        let rig = Rig()
        _ = try rig.key(kVK_F20, down: true)
        let flags: CGEventFlags = [.maskShift, CGEventFlags(rawValue: ModifierKey.leftShift.deviceMask)]
        let shift = try #require(try rig.key(kVK_Shift, down: true, flags: flags))
        #expect(rig.posted == ["59 flags"])
        #expect(shift.flags.contains([.maskShift, .maskControl]))
    }

    @Test func everythingPostedIsTaggedAndIgnoredOnTheWayBack() throws {
        let rig = Rig()
        _ = try rig.key(kVK_F19, down: true)
        _ = try rig.key(kVK_ANSI_K, down: true)
        _ = try rig.key(kVK_F19, down: false)
        let events = rig.events
        #expect(events.count == 3)
        for event in events {
            #expect(event.getIntegerValueField(.eventSourceUserData) == TapOrHoldTap.syntheticTag)
            #expect(rig.tap.handle(event.type, event, proxy: nil) === event)
        }
        #expect(rig.events.count == 3)
        #expect(TapOrHoldTap.syntheticTag != HyperKeyTap.syntheticTag)
    }

    @Test(arguments: [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput])
    func aDisabledTapReleasesTheHold(_ type: CGEventType) throws {
        let rig = Rig()
        try rig.holdControl()
        _ = rig.tap.handle(type, try Self.mouse(.mouseMoved), proxy: nil)
        #expect(rig.posted == ["59 flags", "59 flags"])
        #expect(rig.postedFlags.last == [])
        #expect(try rig.key(kVK_F20, down: false) == nil)
        #expect(rig.posted.count == 2)
    }

    @Test func stoppingAndNewRoutesReleaseTheHold() throws {
        for end in [{ $0.stop() }, { $0.cancelHolds() }, { $0.configure([:]) }] as [(TapOrHoldTap) -> Void] {
            let rig = Rig()
            try rig.holdControl()
            end(rig.tap)
            #expect(rig.posted.count == 2)
            #expect(rig.postedFlags.last == [])
        }
    }

    @Test func aCapsLockTapTurnsTheLockInsteadOfPosting() throws {
        let rig = Rig()
        _ = try rig.key(kVK_F16, down: true)
        _ = try rig.key(kVK_F16, down: false)
        #expect(rig.capsLockToggles == 1)
        #expect(rig.posted.isEmpty)
    }

    @Test func arrowsKeepTheFlagsARealKeyboardGivesThem() throws {
        let rig = Rig()
        _ = try rig.key(kVK_F17, down: true)
        _ = try rig.key(kVK_F17, down: false)
        #expect(rig.postedFlags.first == [.maskSecondaryFn, .maskNumericPad])
    }

    private static func mouse(_ type: CGEventType) throws -> CGEvent {
        try #require(
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left))
    }

    private final class Rig: Sendable {
        private struct Log: @unchecked Sendable {
            var events: [CGEvent] = []
            var capsLockToggles = 0
            var now: TimeInterval = 100
        }

        private final class Recorder: Sendable {
            let log = Mutex(Log())
        }

        private let recorder: Recorder
        let tap: TapOrHoldTap

        init() {
            let recorder = Recorder()
            self.recorder = recorder
            tap = TapOrHoldTap(
                effects: .init(
                    post: { event, _ in recorder.log.withLock { $0.events.append(event) } },
                    toggleCapsLock: { recorder.log.withLock { $0.capsLockToggles += 1 } }),
                uptime: { recorder.log.withLock { $0.now } })
            func key(_ source: String, _ tap: String, _ hold: String) -> TapOrHoldKey {
                TapOrHoldKey(
                    source: RemapKey.named(source)!, tap: RemapKey.named(tap)!, hold: RemapKey.named(hold)!)
            }
            tap.configure([
                kVK_F20: key("capsLock", "escape", "leftControl"),
                kVK_F19: key("space", "space", "leftCommand"),
                kVK_F17: key("tab", "left", "leftOption"),
                kVK_F16: key("capsLock", "capsLock", "leftControl")
            ])
        }

        var events: [CGEvent] { recorder.log.withLock { $0 }.events }
        var capsLockToggles: Int { recorder.log.withLock { $0.capsLockToggles } }
        var postedFlags: [CGEventFlags] {
            // Bits every created event has, which name no key.
            events.map { $0.flags.subtracting(CGEventFlags(rawValue: 0x2000_0100)) }
        }
        var posted: [String] {
            events.map { event in
                let phase = event.type == .keyDown ? "down" : event.type == .keyUp ? "up" : "flags"
                return "\(event.getIntegerValueField(.keyboardEventKeycode)) \(phase)"
            }
        }

        func advance(_ seconds: TimeInterval) { recorder.log.withLock { $0.now += seconds } }

        func key(_ code: Int, down: Bool, flags: CGEventFlags = []) throws -> CGEvent? {
            let event = try #require(
                CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
            event.flags = flags
            // A key from the keyboard carries no sending process.
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            return tap.handle(event.type, event, proxy: nil)
        }

        /// What was posted at the entry reaches this tap again before anything newer.
        func returnPosted() {
            for event in events { _ = tap.handle(event.type, event, proxy: nil) }
        }

        func holdControl() throws {
            _ = try key(kVK_F20, down: true)
            advance(0.2)
            tap.timerFired()
        }
    }
}
