import AppKit
import Carbon.HIToolbox

/// C entry point: reduce to Sendable scalars, then cross in. Listen-only, so nothing changes.
private func modifierTapEventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<ModifierTapMonitor>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.tapWasDisabled() }
        return Unmanaged.passUnretained(event)
    }

    // macOS follows a bare Globe release with key-down 179; it is not a separate key press.
    if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 179 {
        MainActor.assumeIsolated { monitor.ignoreKeyDowns() }
        return Unmanaged.passUnretained(event)
    }
    // A tap-or-hold key acting as a modifier is not that modifier pressed alone.
    let isTapOrHold = event.getIntegerValueField(.eventSourceUserData) == TapOrHoldTap.syntheticTag
    let isFlagsChanged = type == .flagsChanged
    let flagsRaw = event.flags.rawValue
    let keyCode =
        type == .keyDown || isFlagsChanged
        ? Int(event.getIntegerValueField(.keyboardEventKeycode)) : -1
    MainActor.assumeIsolated {
        monitor.process(
            isFlagsChanged: isFlagsChanged, flagsRaw: flagsRaw, keyCode: keyCode, isAlone: !isTapOrHold)
    }
    return Unmanaged.passUnretained(event)
}

/// The listen-only modifier tap. See docs/features/hotkeys.md#modifier-only-shortcuts.
@MainActor
@Observable
final class ModifierTapMonitor: HealthCheckable {
    @MainActor
    struct Installer {
        let create: (CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer) -> CFMachPort?
        let enable: (CFMachPort, Bool) -> Void
        var isEnabled: (CFMachPort) -> Bool = { CGEvent.tapIsEnabled(tap: $0) }
        var currentFlags: () -> UInt64 = { CGEventSource.flagsState(.hidSystemState).rawValue }
        var keyDownCount: () -> UInt32 = {
            CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)
        }

        static let session = Installer(
            create: { mask, callback, userInfo in
                // Appended, so HyperKeyTap's rewrite lands first.
                CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                    eventsOfInterest: mask, callback: callback, userInfo: userInfo)
            },
            enable: { CGEvent.tapEnable(tap: $0, enable: $1) })
    }

    /// True while something is bound and the tap can't be created; the recorder surfaces it.
    private(set) var needsAccessibility = false

    func needsAccessibility(for press: HotKeyPress) -> Bool {
        press.usesModifierTapMonitor && needsAccessibility
    }

    /// Fired on the final release, so the key is up when the action runs; a hold fires while it is down.
    @ObservationIgnored var onTrigger: ((HotKeyPress) -> Void)?

    /// Set while a recorder captures, so editing a binding can't trigger it.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            resetDetectors()
        }
    }

    private let installer: Installer
    private var bound: Set<HotKeyPress> = []
    @ObservationIgnored private var doubleTapDetector = DoubleTapDetector()
    @ObservationIgnored private var modifierDetector = ModifierKeyDetector()
    @ObservationIgnored private var timers: [ModifierKey: PressTimer] = [:]
    private var globeDown = false
    @ObservationIgnored private var lastKeyDownCount: UInt32 = 0
    @ObservationIgnored private var tapPort: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var sessionTokens: [NotificationToken] = []
    private var sessionActive = true
    private var loggedTapFailure = false

    @ObservationIgnored weak var healthTicker: HealthTicker?

    init(installer: Installer = .session) {
        self.installer = installer
    }

    // The tap holds an unretained `self`, so it must not outlive it.
    isolated deinit {
        tearDownTap()
    }

    func start() {
        installObserversIfNeeded()
        syncTapPresence()
    }

    /// Settings' process runs no tap, so its recorders show the main app's answer.
    func adoptNeedsAccessibility(_ needs: Bool) {
        if needsAccessibility != needs { needsAccessibility = needs }
    }

    /// Modifier-only bindings currently assigned; an empty set tears the tap down entirely.
    func update(bound: Set<HotKeyPress>) {
        guard bound != self.bound else { return }
        self.bound = bound
        // Bindings change on an app switch, often mid-chord, so what is held stays known.
        cancelPresses(at: ProcessInfo.processInfo.systemUptime)
        timers = Dictionary(uniqueKeysWithValues: ModifierKey.allCases.compactMap(timer(for:)))
        syncTapPresence()
    }

    // MARK: - Detection

    private func timer(for key: ModifierKey) -> (ModifierKey, PressTimer)? {
        var styles = Set(bound.filter { $0.gesture?.key == .modifier(key) }.map(\.style))
        guard !styles.isEmpty else { return nil }
        // The side-agnostic double press has its own detector; a single one still waits for it.
        if key.modifier.map({ bound.contains(.doubleTap($0)) }) == true { styles.insert(.double) }
        let timer = PressTimer(styles: styles, firesOnPress: false) { [weak self] style in
            guard let self, !cancelAfterHiddenKeyDown(at: ProcessInfo.processInfo.systemUptime) else {
                return
            }
            let press = HotKeyPress(KeyGesture(key: .modifier(key), style: style))
            if bound.contains(press) { onTrigger?(press) }
        }
        return (key, timer)
    }

    fileprivate func ignoreKeyDowns() {
        lastKeyDownCount = installer.keyDownCount()
    }

    /// macOS can take a key before the tap sees it, as inside Secure Input, but still counts it.
    @discardableResult
    private func cancelAfterHiddenKeyDown(at now: TimeInterval) -> Bool {
        let count = installer.keyDownCount()
        guard count != lastKeyDownCount else { return false }
        lastKeyDownCount = count
        cancelPresses(at: now)
        return true
    }

    /// Ends every gesture in progress but keeps which modifiers are held.
    private func cancelPresses(at now: TimeInterval) {
        modifierDetector.cancel()
        _ = doubleTapDetector.handle(.otherInput, at: now)
        resetTimers()
    }

    fileprivate func process(isFlagsChanged: Bool, flagsRaw: UInt64, keyCode: Int, isAlone: Bool) {
        guard !isPaused else { return }
        // `systemUptime` is monotonic, so a wall-clock adjustment can't turn a tap into a hold.
        let now = ProcessInfo.processInfo.systemUptime
        cancelAfterHiddenKeyDown(at: now)
        let input: DoubleTapDetector.Input
        if isFlagsChanged {
            let flags = CGEventFlags(rawValue: flagsRaw)
            let modifiers = Self.modifiers(in: flags)
            if keyCode == kVK_Function { globeDown = flags.contains(.maskSecondaryFn) }
            let keys = ModifierKey.held(in: flagsRaw, globeDown: globeDown)
            let event = modifierDetector.handle(keys, at: now)
            guard isAlone else {
                _ = doubleTapDetector.handle(
                    .modifiers(modifiers, hasOtherModifiers: Self.hasOtherModifiers(in: flags)), at: now)
                cancelPresses(at: now)
                return
            }
            if let event { handleModifier(event) }
            input = .modifiers(modifiers, hasOtherModifiers: Self.hasOtherModifiers(in: flags))
        } else {
            modifierDetector.cancel()
            resetTimers()
            input = .otherInput
        }
        guard let modifier = doubleTapDetector.handle(input, at: now),
            bound.contains(.doubleTap(modifier))
        else { return }
        resetTimers()
        onTrigger?(.doubleTap(modifier))
    }

    private func handleModifier(_ event: ModifierKeyDetector.Event) {
        switch event {
        case .pressed(let key):
            for (other, timer) in timers where other != key { timer.reset() }
            timers[key]?.press()
        case .released(let key, _, let held):
            // Longer than a tap, and a bound hold has fired by now or was let go too early.
            if held { timers[key]?.reset() } else { timers[key]?.release() }
        case .cancelled:
            resetTimers()
        }
    }

    private func resetTimers() {
        for timer in timers.values { timer.reset() }
    }

    private func resetDetectors() {
        doubleTapDetector.reset()
        modifierDetector.reset()
        let now = ProcessInfo.processInfo.systemUptime
        let flags = CGEventFlags(rawValue: installer.currentFlags())
        globeDown = flags.contains(.maskSecondaryFn)
        // A modifier already down when listening starts must not look like a fresh press later.
        _ = modifierDetector.handle(ModifierKey.held(in: flags.rawValue, globeDown: globeDown), at: now)
        _ = doubleTapDetector.handle(
            .modifiers(Self.modifiers(in: flags), hasOtherModifiers: globeDown), at: now)
        cancelPresses(at: now)
        ignoreKeyDowns()
        resetTimers()
    }

    private static func modifiers(in flags: CGEventFlags) -> Set<DoubleTapModifier> {
        var held: Set<DoubleTapModifier> = []
        if flags.contains(.maskControl) { held.insert(.control) }
        if flags.contains(.maskAlternate) { held.insert(.option) }
        if flags.contains(.maskShift) { held.insert(.shift) }
        if flags.contains(.maskCommand) { held.insert(.command) }
        return held
    }

    // Never `maskAlphaShift`: it tracks the latch, killing every tap while Caps Lock is on.
    private static func hasOtherModifiers(in flags: CGEventFlags) -> Bool {
        flags.contains(.maskSecondaryFn)
    }

    // MARK: - Tap lifecycle

    private func installObserversIfNeeded() {
        guard sessionTokens.isEmpty else { return }
        // Fast user switching: another session owns the keyboard, so stop watching.
        let center = NSWorkspace.shared.notificationCenter
        sessionTokens = [
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidResignActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidChange(active: false) }
                }, center: center),
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sessionDidChange(active: true) }
                }, center: center)
        ]
    }

    private func sessionDidChange(active: Bool) {
        sessionActive = active
        resetDetectors()
        syncTapPresence()
    }

    private func syncTapPresence() {
        guard !bound.isEmpty, sessionActive else {
            tearDownTap()
            healthTicker?.unsubscribe(self)
            needsAccessibility = false
            return
        }
        healthTicker?.subscribe(self)
        installTapIfNeeded()
    }

    private func installTapIfNeeded() {
        guard tapPort == nil else { return }
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
        guard
            let port = installer.create(
                mask, modifierTapEventTapCallback, Unmanaged.passUnretained(self).toOpaque())
        else {
            if !loggedTapFailure {
                NSLog("Tinycast: Failed to create modifier event tap")
                loggedTapFailure = true
            }
            needsAccessibility = true
            return
        }
        loggedTapFailure = false
        tapPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        installer.enable(port, true)
        resetDetectors()
        needsAccessibility = false
    }

    private func tearDownTap() {
        resetDetectors()
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tapPort, CFMachPortIsValid(tapPort) {
            installer.enable(tapPort, false)
            CFMachPortInvalidate(tapPort)
        }
        tapPort = nil
    }

    /// Called when the system disables the tap; any half-tracked press is stale by then.
    fileprivate func tapWasDisabled() {
        resetDetectors()
        if let tapPort { installer.enable(tapPort, true) }
    }

    /// One-second watchdog while something is bound. See docs/features/hotkeys.md#lifecycle.
    func healthCheck() {
        guard !bound.isEmpty, sessionActive else { return }
        guard let tapPort else { return installTapIfNeeded() }
        guard CFMachPortIsValid(tapPort) else {
            tearDownTap()
            return installTapIfNeeded()
        }
        guard !installer.isEnabled(tapPort) else { return }
        tapWasDisabled()
        if !installer.isEnabled(tapPort) {
            tearDownTap()
            needsAccessibility = true
        }
    }
}
