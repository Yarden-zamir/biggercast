import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import Tinycast

@MainActor
struct FunctionKeyPassthroughTests {
    nonisolated static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10
    ].map(Int64.init)

    nonisolated static let hyper: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    /// Every modifier mix but none and all four.
    nonisolated static let otherMixes: [CGEventFlags] = (1..<15).map { bits in
        let each: [CGEventFlags] = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        return each.enumerated().reduce(into: CGEventFlags()) { mix, item in
            if bits & (1 << item.offset) != 0 { mix.insert(item.element) }
        }
    }

    /// What macOS adds to F-key events and Caps Lock adds to every event: never modifiers here.
    nonisolated static let ignored: CGEventFlags = [.maskSecondaryFn, .maskNumericPad, .maskAlphaShift]

    /// Left Shift and Right Command device bits, which ride along with their generic masks.
    nonisolated static let deviceBits = CGEventFlags(rawValue: 0x2 | 0x10)

    // MARK: Router

    @Test(arguments: functionKeys)
    func aPlainFunctionKeyPassesUntouched(_ keyCode: Int64) {
        var router = FunctionKeyRouter()
        #expect(router.route(keyDown: true, keyCode: keyCode, flags: []) == .pass)
        #expect(router.route(keyDown: true, keyCode: keyCode, flags: Self.ignored) == .pass)
        #expect(router.route(keyDown: false, keyCode: keyCode, flags: Self.ignored) == .pass)
    }

    @Test(arguments: functionKeys)
    func hyperRunsThePlainKeysShortcut(_ keyCode: Int64) {
        var router = FunctionKeyRouter()
        let flags = Self.hyper.union(Self.ignored).union(Self.deviceBits)
        #expect(router.route(keyDown: true, keyCode: keyCode, flags: flags) == .rewrite(Self.ignored))
        #expect(router.route(keyDown: false, keyCode: keyCode, flags: flags) == .rewrite(Self.ignored))
    }

    @Test(arguments: otherMixes)
    func anyOtherModifierMixSendsThePlainKey(_ mix: CGEventFlags) {
        for keyCode in Self.functionKeys {
            var router = FunctionKeyRouter()
            let flags = mix.union(.maskSecondaryFn).union(Self.deviceBits)
            #expect(router.route(keyDown: true, keyCode: keyCode, flags: flags) == .deliver(.maskSecondaryFn))
        }
    }

    @Test(arguments: [kVK_F11, kVK_F12, kVK_F13, kVK_ANSI_A, kVK_Escape].map(Int64.init))
    func otherKeysPassWhateverTheModifiers(_ keyCode: Int64) {
        var router = FunctionKeyRouter()
        #expect(router.route(keyDown: true, keyCode: keyCode, flags: .maskShift) == .pass)
        #expect(router.route(keyDown: true, keyCode: keyCode, flags: Self.hyper) == .pass)
    }

    @Test func theReleaseFollowsThePressAfterTheModifierIsLetGo() {
        var router = FunctionKeyRouter()
        let f1 = Int64(kVK_F1)
        #expect(router.route(keyDown: true, keyCode: f1, flags: .maskShift) == .deliver([]))
        #expect(router.route(keyDown: true, keyCode: f1, flags: .maskShift) == .deliver([]))
        #expect(router.route(keyDown: false, keyCode: f1, flags: []) == .deliver([]))
        #expect(router.route(keyDown: false, keyCode: f1, flags: []) == .pass)
    }

    @Test func aPlainPressForgetsAnEarlierRoute() {
        var router = FunctionKeyRouter()
        let f2 = Int64(kVK_F2)
        _ = router.route(keyDown: true, keyCode: f2, flags: Self.hyper)
        #expect(router.route(keyDown: true, keyCode: f2, flags: []) == .pass)
        #expect(router.route(keyDown: false, keyCode: f2, flags: []) == .pass)
    }

    // MARK: Tap

    @Test func aModifiedKeyGoesOnlyToTheFrontmostAppAndNeverLoops() throws {
        let rig = TapRig()
        let event = try Self.event(kVK_F1, down: true, flags: [.maskShift, .maskSecondaryFn])
        #expect(rig.session.process(event, type: .keyDown) == nil)
        let delivered = try #require(rig.delivered.withLock { $0.first })
        #expect(delivered.pid == 4242)
        #expect(delivered.event.flags == .maskSecondaryFn)
        #expect(delivered.event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_F1))
        #expect(
            delivered.event.getIntegerValueField(.eventSourceUserData)
                == FunctionKeyPassthroughTap.syntheticTag)

        // The delivered copy carries the tag, so meeting the tap again changes nothing.
        #expect(rig.session.process(delivered.event, type: .keyDown) === delivered.event)
        #expect(rig.delivered.withLock { $0.count } == 1)
    }

    @Test func hyperIsRewrittenInPlaceForCarbonToMatch() throws {
        let rig = TapRig()
        let event = try Self.event(kVK_F3, down: true, flags: Self.hyper.union(.maskSecondaryFn))
        let result = try #require(rig.session.process(event, type: .keyDown))
        #expect(result.flags == .maskSecondaryFn)
        #expect(rig.delivered.withLock { $0.isEmpty })
    }

    @Test func aPlainKeyIsLeftExactlyAsItCame() throws {
        let rig = TapRig()
        let event = try Self.event(kVK_F2, down: true, flags: .maskSecondaryFn)
        let result = try #require(rig.session.process(event, type: .keyDown))
        #expect(result === event)
        #expect(result.flags == .maskSecondaryFn)
    }

    @Test func withNoFrontmostAppTheKeyGoesOnUnchanged() throws {
        let rig = TapRig(frontmost: nil)
        let event = try Self.event(kVK_F5, down: true, flags: .maskCommand)
        #expect(rig.session.process(event, type: .keyDown)?.flags == .maskCommand)
        #expect(rig.delivered.withLock { $0.isEmpty })
    }

    // MARK: Lifecycle

    @Test func offInstallsNothingAndOnInstallsTheTap() async throws {
        let rig = try ManagerRig(trusted: true)
        rig.manager.apply()
        #expect(rig.manager.status == .off)
        #expect(rig.creates.withLock { $0 } == 0)

        rig.settings.functionKeyPassthrough = true
        rig.manager.apply()
        #expect(rig.manager.status == .active)
        try await rig.waitForCreates(1)

        rig.settings.functionKeyPassthrough = false
        rig.manager.apply()
        #expect(rig.manager.status == .off)
    }

    @Test func withoutAccessibilityItSaysSoAndInstallsNothing() async throws {
        let rig = try ManagerRig(trusted: false)
        rig.settings.functionKeyPassthrough = true
        rig.manager.apply()
        #expect(rig.manager.status == .needsAccessibility)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.creates.withLock { $0 } == 0)
    }

    nonisolated static func event(_ keyCode: Int, down: Bool, flags: CGEventFlags) throws -> CGEvent {
        let event = try #require(
            CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: down))
        event.flags = flags
        return event
    }
}

private struct Delivery: @unchecked Sendable {
    let event: CGEvent
    let pid: pid_t
}

/// Shared with the installer's closures, which outlive the stack frame that makes them.
private final class Box<Value: Sendable>: Sendable {
    private let value: Mutex<Value>

    init(_ value: Value) {
        self.value = Mutex(value)
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        value.withLock { body(&$0) }
    }
}

private final class TapRig {
    let delivered = Box<[Delivery]>([])
    let session: FunctionKeyPassthroughTap.Session

    init(frontmost: pid_t? = 4242) {
        let delivered = self.delivered
        let installer = FunctionKeyPassthroughTap.Installer(
            create: { _, _, _, _, _, _ in nil }, enable: { _, _ in },
            deliver: { event, pid in delivered.withLock { $0.append(Delivery(event: event, pid: pid)) } })
        session = FunctionKeyPassthroughTap.Session(installer: installer)
        session.setFrontmost(frontmost)
    }
}

@MainActor
private final class ManagerRig {
    let scratch: ScratchDefaults
    let settings: AppSettings
    let creates = Box(0)
    let manager: FunctionKeyPassthrough

    init(trusted: Bool) throws {
        scratch = try ScratchDefaults("function-keys")
        settings = AppSettings(defaults: scratch.defaults, domain: scratch.name)
        let creates = self.creates
        let installer = FunctionKeyPassthroughTap.Installer(
            create: { _, _, _, _, _, _ in
                creates.withLock { $0 += 1 }
                return nil
            },
            enable: { _, _ in }, deliver: { _, _ in })
        manager = FunctionKeyPassthrough(
            settings: settings, tap: FunctionKeyPassthroughTap(installer: installer), isTrusted: { trusted })
    }

    func waitForCreates(_ count: Int) async throws {
        for _ in 0..<100 where creates.withLock({ $0 }) < count {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(creates.withLock { $0 } == count)
    }
}
