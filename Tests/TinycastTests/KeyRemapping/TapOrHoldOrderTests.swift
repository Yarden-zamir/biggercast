import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

/// What an app receives when the tap's own posts queue behind keys already on their way.
struct TapOrHoldOrderTests {
    /// A post without a proxy joins the back of the tap's own queue.
    @Test func aReleaseQueuedWhenTheTimerFiresStillEndsTheHold() throws {
        let s = Server()
        try s.key(kVK_F20, true)
        s.drain()
        s.now += 0.2
        try s.key(kVK_F20, false)  // already on the tap's port
        s.tap.timerFired()  // the run loop serves timers before sources
        s.drain()
        #expect(s.out.last?.flags.contains(.maskControl) == false, "\(s.names)")
        #expect(s.names == ["59 on", "59 off"])
    }

    @Test func cancellingKeepsAnUndecidedTypingKey() throws {
        let s = Server()
        try s.key(kVK_F19, true)
        try s.key(kVK_ANSI_K, true)
        s.drain()
        s.tap.cancelHolds()
        s.drain()
        #expect(s.names == ["49 down", "49 up", "40 down"])
    }

    /// Main posts waiting keys while the next key is already queued for the tap.
    @Test func cancellingKeepsTypingOrder() throws {
        let s = Server()
        try s.key(kVK_F19, true)
        try s.key(kVK_ANSI_K, true)
        s.drain()
        try s.key(kVK_ANSI_J, true)
        s.tap.cancelHolds()
        s.drain()
        #expect(s.names.filter { !$0.hasPrefix("49") } == ["40 down", "38 down"])
    }

    /// A 60 ms press the tap serves 250 ms late.
    @Test func aStalledTapStillReadsAShortPressAsATap() throws {
        let s = Server()
        try s.key(kVK_F20, true, at: 1000)
        s.drain()
        s.now += 0.25
        try s.key(kVK_F20, false, at: 1000.06)
        s.drain()
        #expect(s.names == ["53 down", "53 up"])
    }

    /// Both keys arrive 250 ms late, and the overdue timer gets its turn between them.
    @Test func anOverdueTimerLeavesALatePressATap() throws {
        let s = Server()
        try s.key(kVK_F19, true, at: 999.75)
        s.drain()
        s.tap.timerFired()
        s.now += 0.06
        try s.key(kVK_F19, false, at: 999.81)
        s.drain()
        #expect(s.names == ["49 down", "49 up"])
    }

    @Test func aReleaseWaitsForItsPressThroughAStall() throws {
        let s = Server()
        try s.key(kVK_F20, true)
        s.drain()
        s.now += 0.2
        try s.key(kVK_F20, false)
        s.tap.timerFired()
        s.now += 0.15
        s.drain()
        #expect(s.names == ["59 on", "59 off"])
    }

    private final class Server: @unchecked Sendable {
        var now: TimeInterval = 1000
        var queue: [CGEvent] = []
        var out: [CGEvent] = []
        private(set) var tap: TapOrHoldTap!
        let proxy = CGEventTapProxy(bitPattern: 1)!

        init() {
            tap = TapOrHoldTap(
                effects: .init(
                    post: { [unowned self] event, proxy in
                        if proxy == nil { queue.append(event) } else { out.append(event) }
                    }, toggleCapsLock: {}),
                uptime: { [unowned self] in now })
            tap.configure([
                kVK_F20: TapOrHoldKey(
                    source: .named("capsLock")!, tap: .named("escape")!, hold: .named("leftControl")!),
                kVK_F19: TapOrHoldKey(
                    source: .named("space")!, tap: .named("space")!, hold: .named("leftCommand")!)
            ])
        }

        func key(_ code: Int, _ down: Bool, at time: TimeInterval? = nil) throws {
            let event = try #require(
                CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
            event.flags = []
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            if let time { event.timestamp = UInt64(time * 1e9) }
            queue.append(event)
        }

        func drain() {
            while !queue.isEmpty {
                let event = queue.removeFirst()
                if let passed = tap.handle(event.type, event, proxy: proxy) { out.append(passed) }
            }
        }

        var names: [String] {
            out.map {
                let code = $0.getIntegerValueField(.keyboardEventKeycode)
                if $0.type == .flagsChanged {
                    return
                        "\(code) \($0.flags.contains(.maskControl) || $0.flags.contains(.maskCommand) ? "on" : "off")"
                }
                return "\(code) \($0.type == .keyDown ? "down" : "up")"
            }
        }
    }
}
