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
        let isEnabled: @Sendable (CFMachPort) -> Bool
        /// Posting to one process skips the hotkey matcher, so the plain key can't loop back.
        let deliver: @Sendable (CGEvent, pid_t) -> Void

        static let hid = Installer(
            create: {
                CGEvent.tapCreate(
                    tap: $0, place: $1, options: $2, eventsOfInterest: $3, callback: $4, userInfo: $5)
            },
            enable: { CGEvent.tapEnable(tap: $0, enable: $1) },
            isEnabled: { CGEvent.tapIsEnabled(tap: $0) },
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

    /// Nil until the worker has installed the tap, so a rebuild never races its own start.
    var isEnabled: Bool? { session?.isPortEnabled }

    /// The current session's outcome: installed, or refused as macOS does without Accessibility.
    var onInstall: (@MainActor (Bool) -> Void)?
    private var sessionID = UUID()

    func enable(frontmost: pid_t?, hyperChords: Set<UInt64>) {
        guard session?.isActive != true else {
            session?.setFrontmost(frontmost)
            session?.setHyperChords(hyperChords)
            return
        }
        let id = UUID()
        sessionID = id
        // A late report from a replaced session must not touch the one that took its place.
        let session = Session(installer: installer) { [weak self] installed in
            guard let self, self.sessionID == id else { return }
            self.onInstall?(installed)
        }
        session.setFrontmost(frontmost)
        session.setHyperChords(hyperChords)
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
            /// The app each delivered press went to, so its repeats and release follow it there.
            var targets: [Int64: pid_t] = [:]
        }

        private let state = Mutex(State())
        private let installer: Installer
        private let onInstall: @MainActor @Sendable (Bool) -> Void

        init(installer: Installer, onInstall: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
            self.installer = installer
            self.onInstall = onInstall
        }

        var isActive: Bool { state.withLock { $0.isActive } }

        var isPortEnabled: Bool? {
            state.withLock { $0.installation.map { installer.isEnabled($0.port) } }
        }

        func setFrontmost(_ pid: pid_t?) {
            state.withLock { $0.frontmost = pid }
        }

        func setHyperChords(_ chords: Set<UInt64>) {
            state.withLock { $0.router.hyperChords = chords }
        }

        /// Nil swallows the event; anything else continues down the chain to Carbon and the app.
        func process(_ event: CGEvent, type: CGEventType) -> CGEvent? {
            guard type == .keyDown || type == .keyUp,
                event.getIntegerValueField(.eventSourceUserData) != FunctionKeyPassthroughTap.syntheticTag
            else { return event }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let (action, target) = state.withLock { state in
                let action = state.router.route(
                    keyDown: type == .keyDown, isRepeat: isRepeat, keyCode: keyCode, flags: event.flags)
                guard case .deliver = action else { return (action, nil as pid_t?) }
                // A fresh press goes where typing goes now; only its repeats and release follow it.
                let target =
                    type == .keyDown && !isRepeat
                    ? state.frontmost : state.targets[keyCode] ?? state.frontmost
                if type == .keyUp { state.targets[keyCode] = nil } else { state.targets[keyCode] = target }
                return (action, target)
            }
            switch action {
            case .pass:
                return event
            case .rewrite(let flags):
                event.flags = flags
                return event
            case .deliver(let flags):
                // With no app to receive it, the key goes on unchanged rather than vanishing.
                guard let target, let copy = event.copy() else { return event }
                copy.flags = flags
                copy.setIntegerValueField(.eventSourceUserData, value: FunctionKeyPassthroughTap.syntheticTag)
                installer.deliver(copy, target)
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
                guard isActive else { return }
                guard
                    let port = installer.create(
                        .cghidEventTap, .tailAppendEventTap, .defaultTap, CGEventMask(mask),
                        functionKeyTapCallback, Unmanaged.passUnretained(self).toOpaque())
                else {
                    Task { @MainActor [onInstall] in onInstall(false) }
                    return
                }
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
                Task { @MainActor [onInstall] in onInstall(true) }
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
