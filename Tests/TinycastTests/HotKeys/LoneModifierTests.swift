import Carbon.HIToolbox
import CoreFoundation
import CoreGraphics
import Testing

@testable import Tinycast

@MainActor
struct LoneModifierTests {
    @Test func aLoneCommandFires() throws {
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)])
        keyboard.command(down: true)
        keyboard.command(down: false)
        #expect(keyboard.triggered == [.modifier(.leftCommand)])
    }

    @Test func aKeyTheTapNeverSeesStillMakesItAChord() throws {
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)])
        keyboard.command(down: true)
        keyboard.keyDowns += 1
        keyboard.command(down: false)
        #expect(keyboard.triggered.isEmpty)

        keyboard.command(down: true)
        keyboard.command(down: false)
        #expect(keyboard.triggered == [.modifier(.leftCommand)])
    }

    @Test(arguments: [HotKeyPress.doubleModifier(.leftCommand), .doubleTap(.command)])
    func hiddenKeysBreakADoublePress(_ binding: HotKeyPress) throws {
        let keyboard = try ModifierKeyboard(bound: [binding])
        for _ in 0..<2 {
            keyboard.command(down: true)
            keyboard.keyDowns += 1
            keyboard.command(down: false)
        }
        #expect(keyboard.triggered.isEmpty)
    }

    @Test(arguments: [HotKeyPress.doubleModifier(.leftCommand), .doubleTap(.command)])
    func aCleanDoublePressFires(_ binding: HotKeyPress) throws {
        let keyboard = try ModifierKeyboard(bound: [binding])
        for _ in 0..<2 {
            keyboard.command(down: true)
            keyboard.command(down: false)
        }
        #expect(keyboard.triggered == [binding])
    }

    @Test func typingBeforeThePressDoesNotBlockIt() throws {
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)])
        keyboard.keyDowns += 5
        keyboard.command(down: true)
        keyboard.command(down: false)
        #expect(keyboard.triggered == [.modifier(.leftCommand)])
    }

    @Test func aTapOrHoldKeyHeldAsAModifierIsNotThatModifierAlone() throws {
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)])
        keyboard.command(down: true, tag: TapOrHoldTap.syntheticTag)
        keyboard.command(down: false, tag: TapOrHoldTap.syntheticTag)
        #expect(keyboard.triggered.isEmpty)
    }

    @Test func aHeldModifierFiresWhileItIsStillDown() async throws {
        let hold = HotKeyPress(
            KeyGesture(key: .modifier(.leftCommand), style: PressStyle(taps: 1, holds: true)))
        let keyboard = try ModifierKeyboard(bound: [hold, .modifier(.leftCommand)])
        keyboard.command(down: true)
        for _ in 0..<40 where keyboard.triggered.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(keyboard.triggered == [hold])
        keyboard.command(down: false)
        #expect(keyboard.triggered == [hold])
    }

    @Test func anAppSwitchDuringAChordFiresNoLoneModifier() throws {
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)])
        let command = CGEventFlags.maskCommand.rawValue | ModifierKey.leftCommand.deviceMask
        let both = command | CGEventFlags.maskControl.rawValue | ModifierKey.leftControl.deviceMask
        keyboard.command(down: true)
        keyboard.send(.flagsChanged, keyCode: kVK_Control, flags: both)
        keyboard.keyDowns += 1
        keyboard.bind([.modifier(.leftCommand), .doubleModifier(.rightOption)])
        keyboard.send(.flagsChanged, keyCode: kVK_Control, flags: command)
        keyboard.command(down: false)
        #expect(keyboard.triggered.isEmpty)
    }

    @Test func aModifierHeldWhenListeningStartsIsNotAFreshPress() throws {
        let command = CGEventFlags.maskCommand.rawValue | ModifierKey.leftCommand.deviceMask
        let both = command | CGEventFlags.maskControl.rawValue | ModifierKey.leftControl.deviceMask
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)], held: both)
        keyboard.send(.flagsChanged, keyCode: kVK_Control, flags: command)
        keyboard.command(down: false)
        #expect(keyboard.triggered.isEmpty)
    }

    @Test func aGlobeHeldWhenListeningStartsMakesAChord() throws {
        let globe = CGEventFlags.maskSecondaryFn.rawValue
        let command = CGEventFlags.maskCommand.rawValue | ModifierKey.leftCommand.deviceMask
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)], held: globe)
        keyboard.send(.flagsChanged, keyCode: kVK_Command, flags: globe | command)
        keyboard.send(.flagsChanged, keyCode: kVK_Command, flags: globe)
        #expect(keyboard.triggered.isEmpty)
    }

    /// A tap-or-hold key can keep a release back and post it again with its own tag.
    @Test func aReleaseThatWaitedDoesNotBreakTheNextPress() throws {
        let keyboard = try ModifierKeyboard(bound: [.modifier(.leftCommand)])
        keyboard.command(down: true)
        keyboard.keyDowns += 1
        keyboard.command(down: false, tag: TapOrHoldTap.syntheticTag)
        keyboard.globe(down: true)
        keyboard.keyDowns += 1
        keyboard.globe(down: false, tag: TapOrHoldTap.syntheticTag)
        #expect(keyboard.triggered.isEmpty)
        keyboard.command(down: true)
        keyboard.command(down: false)
        #expect(keyboard.triggered == [.modifier(.leftCommand)])
    }

    @Test func theKeyMacOSSendsAfterGlobeIsNotAPress() throws {
        let keyboard = try ModifierKeyboard(bound: [.doubleGlobe])
        for _ in 0..<2 {
            keyboard.globe(down: true)
            keyboard.globe(down: false)
            keyboard.keyDowns += 1
            keyboard.send(.keyDown, keyCode: 179, flags: 0)
        }
        #expect(keyboard.triggered == [.doubleGlobe])
    }
}

/// Feeds events to the monitor's own callback, with the system's key-down count under test control.
@MainActor
private final class ModifierKeyboard {
    var keyDowns: UInt32 = 100
    private(set) var triggered: [HotKeyPress] = []
    private var monitor: ModifierTapMonitor?
    private var callback: CGEventTapCallBack?
    private var userInfo: UnsafeMutableRawPointer?

    init(bound: Set<HotKeyPress>, held: UInt64 = 0) throws {
        var context = CFMachPortContext()
        let port = try #require(CFMachPortCreate(nil, { _, _, _, _ in }, &context, nil))
        let monitor = ModifierTapMonitor(
            installer: .init(
                create: { [weak self] _, callback, userInfo in
                    self?.callback = callback
                    self?.userInfo = userInfo
                    return port
                },
                enable: { _, _ in },
                isEnabled: { _ in true },
                currentFlags: { held },
                keyDownCount: { [weak self] in self?.keyDowns ?? 0 }))
        monitor.onTrigger = { [weak self] in self?.triggered.append($0) }
        self.monitor = monitor
        monitor.update(bound: bound)
        _ = try #require(callback)
    }

    func bind(_ presses: Set<HotKeyPress>) { monitor?.update(bound: presses) }

    func command(down: Bool, tag: Int64 = 0) {
        let flags = CGEventFlags.maskCommand.rawValue | ModifierKey.leftCommand.deviceMask
        send(.flagsChanged, keyCode: kVK_Command, flags: down ? flags : 0, tag: tag)
    }

    func globe(down: Bool, tag: Int64 = 0) {
        send(
            .flagsChanged, keyCode: kVK_Function,
            flags: down ? CGEventFlags.maskSecondaryFn.rawValue : 0, tag: tag)
    }

    func send(_ type: CGEventType, keyCode: Int, flags: UInt64, tag: Int64 = 0) {
        guard
            let event = CGEvent(
                keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true),
            let proxy = OpaquePointer(bitPattern: 1)
        else { return }
        event.type = type
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        event.flags = CGEventFlags(rawValue: flags)
        _ = callback?(proxy, type, event, userInfo)
    }
}
