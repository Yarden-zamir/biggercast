import AppKit
import Carbon.HIToolbox
@preconcurrency import IOKit.hidsystem
import Synchronization

// Snapshot the mutable C global, which concurrent code may not read.
private let machTaskSelf = mach_task_self_

private func tapOrHoldCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<TapOrHoldTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type, event, proxy: proxy).map { Unmanaged.passUnretained($0) }
}

/// The modifying tap that turns carriers into keys, on its own thread like `HyperKeyTap`.
final class TapOrHoldTap: TapOrHoldTapping {
    /// The effects on the system, so a suite can drive events without posting any.
    struct Effects: Sendable {
        /// With a proxy the event goes on from this tap; without one it enters like a key press.
        let post: @Sendable (CGEvent, CGEventTapProxy?) -> Void
        let toggleCapsLock: @Sendable () -> Void

        static let system = Effects(
            post: { event, proxy in
                if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cghidEventTap) }
            },
            toggleCapsLock: CapsLockLatch.toggle)
    }

    /// FourCC "TYTH". Hyper and snippets must still see these events, so none of their tags fit.
    static let syntheticTag: Int64 = 0x5459_5448

    // Events are only touched under the lock, and Core Foundation allows cross-thread control.
    private struct State: @unchecked Sendable {
        var engine = TapOrHoldEngine<CGEvent>()
        var port: CFMachPort?
        var runLoop: CFRunLoop?
        var timer: CFRunLoopTimer?
        var isRunning = true
        /// Posted at the entry and not back at this tap yet; what follows must queue behind them.
        var inFlight = 0
        var lastPostAt: TimeInterval = 0
        /// How late the last key got here. Its release is probably as late, so the timer waits too.
        var lag: TimeInterval = 0
    }

    /// A posted event that has not come back by then never will, so order stops depending on it.
    private static let maxFlight: TimeInterval = 1

    private let state = Mutex(State())
    private let effects: Effects
    private let uptime: @Sendable () -> TimeInterval

    init(
        effects: Effects,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.effects = effects
        self.uptime = uptime
    }

    /// Nil when macOS refuses the tap, as it does without the Accessibility grant.
    static func install() -> TapOrHoldTap? {
        let tap = TapOrHoldTap(effects: .system)
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
            .otherMouseDragged, .scrollWheel
        ]
        guard
            let port = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: types.reduce(0) { $0 | (1 << $1.rawValue) },
                callback: tapOrHoldCallback, userInfo: Unmanaged.passUnretained(tap).toOpaque())
        else { return nil }
        tap.start(port)
        return tap
    }

    var isEnabled: Bool {
        state.withLock { $0.port.map { CGEvent.tapIsEnabled(tap: $0) } } ?? false
    }

    func configure(_ routes: [Int: TapOrHoldKey]) {
        state.withLock { perform($0.engine.configure(routes), &$0, proxy: nil) }
    }

    func cancelHolds() {
        state.withLock { perform($0.engine.reset(), &$0, proxy: nil) }
    }

    func stop() {
        state.withLock { state in
            perform(state.engine.reset(), &state, proxy: nil)
            state.isRunning = false
            guard let runLoop = state.runLoop else { return }
            // A queued stop also covers closing before the worker enters its run loop.
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(runLoop)
        }
    }

    // MARK: - Events

    /// Nil swallows the event. Posts happen under the lock, so a release never overtakes its press.
    func handle(_ type: CGEventType, _ event: CGEvent, proxy: CGEventTapProxy?) -> CGEvent? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            state.withLock { state in
                state.inFlight = 0
                // Whatever was released meanwhile went unseen, so nothing may stay held.
                perform(state.engine.reset(), &state, proxy: nil)
                if state.isRunning, let port = state.port { CGEvent.tapEnable(tap: port, enable: true) }
            }
            return event
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticTag else {
            state.withLock { $0.inFlight = max($0.inFlight - 1, 0) }
            return event
        }
        guard let kind = Self.kind(of: type, event) else { return event }
        // A key another process posts carries the flags its sender chose, as with a real modifier.
        if case .key = kind, event.getIntegerValueField(.eventSourceUnixProcessID) != 0 { return event }
        let passes = state.withLock { state in
            let now = uptime()
            if now - state.lastPostAt > Self.maxFlight { state.inFlight = 0 }
            let time = Self.time(of: event, now: now)
            state.lag = now - time
            // Straight on from here, a key would overtake what is still on its way to this tap.
            let isQueueing = state.inFlight > 0
            let proxy = isQueueing ? nil : proxy
            // A key that waits outlives this callback, so the engine keeps a copy.
            let kept = state.engine.isHoldingBackKeys ? event.copy() ?? event : event
            let outputs = state.engine.handle(
                TapOrHoldEngine.Input(
                    kind: kind, flags: event.flags.rawValue, time: time, event: kept
                ))
            defer { scheduleTimer(state) }
            guard case .forward(let last, let flags) = outputs.last, last === event || last === kept,
                !(isQueueing && kind.isKey)
            else {
                perform(outputs, &state, proxy: proxy)
                return false
            }
            perform(outputs.dropLast(), &state, proxy: proxy)
            if flags != 0 { event.flags.insert(CGEventFlags(rawValue: flags)) }
            return true
        }
        return passes ? event : nil
    }

    /// Turns an undecided press into a hold once its time is up.
    func timerFired() {
        state.withLock { state in
            perform(state.engine.expire(at: uptime() - state.lag), &state, proxy: nil)
            scheduleTimer(state)
        }
    }

    /// When the key moved, not when this thread got to it. A time that makes no sense is ignored.
    private static func time(of event: CGEvent, now: TimeInterval) -> TimeInterval {
        let time = TimeInterval(event.timestamp) / 1e9
        return (now - 2...now).contains(time) ? time : now
    }

    private static func kind(of type: CGEventType, _ event: CGEvent) -> TapOrHoldEngine<CGEvent>.Kind? {
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyDown:
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            return .key(code, isRepeat ? .autorepeat : .down)
        case .keyUp:
            return .key(code, .up)
        case .flagsChanged:
            return .key(code, isModifierDown(code, flags: event.flags) ? .down : .up)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return .click
        case .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .scrollWheel:
            return .pointer
        default:
            return nil
        }
    }

    private static func isModifierDown(_ code: Int, flags: CGEventFlags) -> Bool {
        if code == kVK_Function { return flags.contains(.maskSecondaryFn) }
        guard let id = RemapKey.recorded(code)?.id, let key = ModifierKey(rawValue: id) else { return true }
        return key.isHeld(in: flags.rawValue)
    }

    // MARK: - Output

    private func perform(
        _ outputs: some Sequence<TapOrHoldEngine<CGEvent>.Output>, _ state: inout State,
        proxy: CGEventTapProxy?
    ) {
        for output in outputs {
            switch output {
            case .forward(let event, let flags):
                if flags != 0 { event.flags.insert(CGEventFlags(rawValue: flags)) }
                // Tagged, because one posted without a proxy meets this tap again.
                event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                post(event, &state, proxy: proxy)
            case .send(.capsLock, let phase, _):
                // A posted Caps Lock event does not move the lock itself.
                if phase == .down { effects.toggleCapsLock() }
            case .send(let key, let phase, let flags):
                if let event = Self.event(for: key, phase, flags: flags) {
                    post(event, &state, proxy: proxy)
                }
            }
        }
    }

    private func post(_ event: CGEvent, _ state: inout State, proxy: CGEventTapProxy?) {
        if proxy == nil {
            state.inFlight += 1
            state.lastPostAt = uptime()
        }
        effects.post(event, proxy)
    }

    private static func event(
        for key: RemapKey, _ phase: TapOrHoldEngine<CGEvent>.KeyPhase, flags: UInt64
    ) -> CGEvent? {
        guard let code = key.virtualKeyCode,
            let event = CGEvent(
                keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: phase != .up)
        else { return nil }
        // Arrows and F-keys carry these flags on a real keyboard, and a new event already has them.
        let own = event.flags.intersection([.maskSecondaryFn, .maskNumericPad])
        event.flags = CGEventFlags(rawValue: flags).union(own)
        if phase == .autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        event.setIntegerValueField(.eventSourceUserData, value: syntheticTag)
        return event
    }

    // MARK: - Thread

    private func scheduleTimer(_ state: borrowing State) {
        guard let timer = state.timer else { return }
        let delay = state.engine.deadline.map { $0 + state.lag - uptime() } ?? Self.never
        CFRunLoopTimerSetNextFireDate(timer, CFAbsoluteTimeGetCurrent() + delay)
    }

    private static let never: TimeInterval = 1e9

    private func start(_ port: CFMachPort) {
        state.withLock { $0.port = port }
        let thread = Thread { [self] in run() }
        thread.name = "com.tinycast.tap-or-hold"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func run() {
        autoreleasepool {
            guard let port = state.withLock({ $0.port }) else { return }
            defer {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            let never = CFAbsoluteTimeGetCurrent() + Self.never
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0),
                let runLoop = CFRunLoopGetCurrent(),
                let timer = CFRunLoopTimerCreateWithHandler(
                    kCFAllocatorDefault, never, Self.never, 0, 0, { [weak self] _ in self?.timerFired() })
            else { return }
            CFRunLoopAddSource(runLoop, source, .defaultMode)
            CFRunLoopAddTimer(runLoop, timer, .defaultMode)
            defer {
                CFRunLoopRemoveSource(runLoop, source, .defaultMode)
                CFRunLoopTimerInvalidate(timer)
            }
            let shouldRun = state.withLock { state in
                state.runLoop = runLoop
                state.timer = timer
                return state.isRunning
            }
            guard shouldRun else { return }
            CFRunLoopRun()
        }
    }
}

/// Caps Lock's latch lives in IOHIDSystem, out of reach of a posted event.
private enum CapsLockLatch {
    static func toggle() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = IO_OBJECT_NULL
        IOServiceOpen(service, machTaskSelf, UInt32(kIOHIDParamConnectType), &connect)
        guard connect != IO_OBJECT_NULL else { return }
        defer { IOServiceClose(connect) }
        var isOn = false
        IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &isOn)
        IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), !isOn)
    }
}
