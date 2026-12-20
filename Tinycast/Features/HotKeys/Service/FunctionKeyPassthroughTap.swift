import AppKit
import Synchronization

private func functionKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<FunctionKeyPassthroughTap.Session>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        session.reenable()
        return Unmanaged.passUnretained(event)
    }
    return session.process(event, type: type).map { Unmanaged.passUnretained($0) }
}

/// Owns the F1–F10 tap. See docs/features/hotkeys.md#function-key-passthrough.
@MainActor
final class FunctionKeyPassthroughTap {
    /// The CoreGraphics calls the worker makes, so a suite can drive events without a real tap.
    struct Installer: Sendable {
        let create:
            @Sendable (
                CGEventTapLocation, CGEventTapPlacement, CGEventTapOptions, CGEventMask,
                CGEventTapCallBack, UnsafeMutableRawPointer?
            ) -> CFMachPort?
        let enable: @Sendable (CFMachPort, Bool) -> Void
        /// Posting to one process skips the global hotkey matcher, so the plain key can't loop back.
        let deliver: @Sendable (CGEvent, pid_t) -> Void

        static let hid = Installer(
            create: {
                CGEvent.tapCreate(
                    tap: $0, place: $1, options: $2, eventsOfInterest: $3, callback: $4, userInfo: $5)
            },
            enable: { CGEvent.tapEnable(tap: $0, enable: $1) },
            deliver: { $0.postToPid($1) })
    }

    /// FourCC "TYFK", so the tap passes over the copies it delivers.
    nonisolated static let syntheticTag: Int64 = 0x5459_464B

    private let installer: Installer
    private var session: Session?

    init(installer: Installer = .hid) {
        self.installer = installer
    }

    isolated deinit {
        session?.stop()
    }

    var isEnabled: Bool { session?.isActive == true }

    func enable(frontmost: pid_t?) {
        guard session?.isActive != true else { return session?.setFrontmost(frontmost) ?? () }
        let session = Session(installer: installer)
        session.setFrontmost(frontmost)
        self.session = session
        let thread = Thread { session.run() }
        thread.name = "com.tinycast.function-keys"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func setFrontmost(_ pid: pid_t?) {
        session?.setFrontmost(pid)
    }

    func disable() {
        session?.stop()
        session = nil
    }

    final class Session: Sendable {
        // Core Foundation allows cross-thread run-loop control; only the worker uses the port.
        private struct Installation: @unchecked Sendable {
            let port: CFMachPort
            let runLoop: CFRunLoop
        }

        private struct State {
            var isActive = true
            var installation: Installation?
            var router = FunctionKeyRouter()
            var frontmost: pid_t?
        }

        private let state = Mutex(State())
        private let installer: Installer

        init(installer: Installer) {
            self.installer = installer
        }

        var isActive: Bool { state.withLock { $0.isActive } }

        func setFrontmost(_ pid: pid_t?) {
            state.withLock { $0.frontmost = pid }
        }

        /// Nil swallows the event; anything else continues down the chain to Carbon and the app.
        func process(_ event: CGEvent, type: CGEventType) -> CGEvent? {
            guard type == .keyDown || type == .keyUp,
                event.getIntegerValueField(.eventSourceUserData) != FunctionKeyPassthroughTap.syntheticTag
            else { return event }
            let (action, frontmost) = state.withLock { state in
                let action = state.router.route(
                    keyDown: type == .keyDown,
                    keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
                return (action, state.frontmost)
            }
            switch action {
            case .pass:
                return event
            case .rewrite(let flags):
                event.flags = flags
                return event
            case .deliver(let flags):
                // With no app to receive it, the key goes on unchanged rather than vanishing.
                guard let frontmost, let copy = event.copy() else { return event }
                copy.flags = flags
                copy.setIntegerValueField(.eventSourceUserData, value: FunctionKeyPassthroughTap.syntheticTag)
                installer.deliver(copy, frontmost)
                return nil
            }
        }

        func stop() {
            state.withLock { state in
                state.isActive = false
                guard let runLoop = state.installation?.runLoop else { return }
                // A queued stop also covers closing before the worker enters its run loop.
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopStop(CFRunLoopGetCurrent())
                }
                CFRunLoopWakeUp(runLoop)
            }
        }

        func run() {
            autoreleasepool {
                defer {
                    state.withLock {
                        $0.isActive = false
                        $0.installation = nil
                    }
                }
                let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
                // After the Hyper Key's head-inserted tap, so a Hyper chord arrives already built.
                guard isActive,
                    let port = installer.create(
                        .cghidEventTap, .tailAppendEventTap, .defaultTap, CGEventMask(mask),
                        functionKeyTapCallback, Unmanaged.passUnretained(self).toOpaque())
                else { return }
                defer {
                    installer.enable(port, false)
                    CFMachPortInvalidate(port)
                }
                guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0),
                    let runLoop = CFRunLoopGetCurrent()
                else { return }
                CFRunLoopAddSource(runLoop, source, .defaultMode)
                defer { CFRunLoopRemoveSource(runLoop, source, .defaultMode) }
                let shouldRun = state.withLock { state in
                    guard state.isActive else { return false }
                    state.installation = Installation(port: port, runLoop: runLoop)
                    return true
                }
                guard shouldRun else { return }
                CFRunLoopRun()
            }
        }

        func reenable() {
            state.withLock { state in
                guard state.isActive, let port = state.installation?.port else { return }
                installer.enable(port, true)
            }
        }
    }
}
