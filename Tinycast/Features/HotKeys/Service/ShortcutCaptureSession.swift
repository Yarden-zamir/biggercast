import AppKit
import Carbon.HIToolbox

/// Local monitors for the one active recording. See docs/features/hotkeys.md#recorder.
@MainActor
@Observable
final class ShortcutCaptureSession {
    struct Conflict: Equatable {
        let press: HotKeyPress
        let owner: String
    }

    enum Mode: Equatable {
        /// A clicked recorder field: every key is captured, and a commit ends the recording.
        case field
        /// Onboarding's open listener: plain keys pass through, and macOS's shortcuts count too.
        case live
    }

    var physicalReady = false
    private(set) var physicalError: String?
    private(set) var pendingBare: KeyShortcut?
    private(set) var heldModifiers: NSEvent.ModifierFlags = []
    private(set) var heldGlobe = false
    private(set) var heldModifier: ModifierKey?
    private(set) var awaitingSecondModifier: ModifierKey?
    private(set) var conflict: Conflict?
    private(set) var pressedCurrentBinding = false
    @ObservationIgnored private var mode = Mode.field
    @ObservationIgnored private var index = 0

    /// The applied Hyper route, read here too because Secure Input hides keystrokes from the tap.
    @ObservationIgnored var hyperRoute: HyperKeyRoute? {
        didSet { if hyperRoute != oldValue { hyperKeyDown = false } }
    }
    @ObservationIgnored private var hyperKeyDown = false

    private static let conflictDwell: Duration = .seconds(1.5)
    private static let chordModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var conflictReset: Task<Void, Never>?
    @ObservationIgnored private var modifierCommit: Task<Void, Never>?
    @ObservationIgnored private weak var activeRecorderView: NSView?
    /// The same recognizer the global monitor uses, so recording needs no tap and no grant.
    @ObservationIgnored private var detector = ModifierKeyDetector()

    func start(action: HotKeyAction?, index: Int = 0, mode: Mode, hotKeys: HotKeyManager) {
        stop()
        self.mode = mode
        self.index = index
        heldModifiers = NSEvent.modifierFlags.intersection(Self.chordModifiers)
        _ = detector.handle(
            ModifierKey.held(in: UInt64(NSEvent.modifierFlags.rawValue), globeDown: false),
            at: ProcessInfo.processInfo.systemUptime)
        detector.cancel()

        // Main-thread handlers that predate actor annotations; only Sendable pieces cross in.
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { [weak self, weak hotKeys] event in
                let keyCode = Int(event.keyCode)
                let flags = event.modifierFlags
                let repeated = event.isARepeat
                let consumed = MainActor.assumeIsolated {
                    guard let self, let hotKeys else { return true }
                    guard !repeated else { return self.mode == .field }
                    guard let action else {
                        self.recordPhysical(keyCode, hotKeys: hotKeys)
                        return true
                    }
                    return self.handleKeyDown(
                        keyCode: keyCode, flags: flags, action: action,
                        hotKeys: hotKeys)
                }
                return consumed ? nil : event
            })
        {
            monitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyUp,
            handler: { [weak self] event in
                let keyCode = Int(event.keyCode)
                MainActor.assumeIsolated { self?.handleKeyUp(keyCode: keyCode) }
                return event
            })
        {
            monitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: .flagsChanged,
            handler: { [weak self, weak hotKeys] event in
                let all = event.modifierFlags
                let keyCode = Int(event.keyCode)
                let timestamp = event.timestamp
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.heldModifiers = self.hyperized(all).intersection(Self.chordModifiers)
                    if keyCode == kVK_Function { self.heldGlobe = all.contains(.function) }
                    guard let hotKeys else { return }
                    guard let action else {
                        if keyCode == kVK_CapsLock || keyCode == kVK_Function && self.heldGlobe
                            || ModifierKey.allCases.contains(where: {
                                $0.isHeld(in: UInt64(all.rawValue))
                                    && $0.rawValue == RemapKey.recorded(keyCode)?.id
                            })
                        {
                            self.recordPhysical(keyCode, hotKeys: hotKeys)
                        }
                        return
                    }
                    if !self.heldModifiers.isEmpty || self.heldGlobe { self.pendingBare = nil }
                    self.handleModifiers(
                        all.rawValue,
                        at: timestamp, action: action,
                        hotKeys: hotKeys)
                }
                return event
            })
        {
            monitors.append(monitor)
        }

        // A click ends a field's recording then travels on, so one click can move to another row.
        if mode == .field,
            let monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown],
                handler: { @MainActor [weak self, weak hotKeys] event in
                    guard self?.activeRecorderContains(event) != true else { return event }
                    hotKeys?.recordingAction = nil
                    return event
                })
        {
            monitors.append(monitor)
        }

        // Local monitors go quiet on resign key, so treat it as a cancel and unpause.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak hotKeys] _ in
            MainActor.assumeIsolated { hotKeys?.recordingAction = nil }
        }
    }

    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        conflictReset?.cancel()
        conflictReset = nil
        cancelModifierCommit()
        conflict = nil
        physicalReady = false
        physicalError = nil
        pendingBare = nil
        heldModifiers = []
        heldGlobe = false
        heldModifier = nil
        hyperKeyDown = false
        detector.reset()
        activeRecorderView = nil
        pressedCurrentBinding = false
        mode = .field
    }

    func setActiveRecorderView(_ view: NSView) {
        activeRecorderView = view
    }

    func clearActiveRecorderView(_ view: NSView) {
        if activeRecorderView === view { activeRecorderView = nil }
    }

    private func activeRecorderContains(_ event: NSEvent) -> Bool {
        guard let view = activeRecorderView, event.window === view.window else { return false }
        return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    func recordPhysical(_ code: Int, hotKeys: HotKeyManager) {
        if code == kVK_Escape {
            hotKeys.recordingAction = nil
            return
        }
        guard physicalReady else { return }
        if let key = RemapKey.recorded(code) {
            if !hotKeys.finishPhysical(key) { physicalError = String(localized: "Choose another key") }
        } else {
            physicalError = String(localized: "Choose another key")
        }
    }

    /// False hands the key back to the window: a field takes every key, so nothing beeps or leaks.
    func handleKeyDown(
        keyCode: Int, flags: NSEvent.ModifierFlags,
        action: HotKeyAction, hotKeys: HotKeyManager
    ) -> Bool {
        // A key press makes any modifier held at the moment part of a combo, not a tap.
        detector.cancel()
        cancelModifierCommit()
        if isHyperKey(keyCode) {
            hyperKeyDown = true
            heldModifiers = hyperized(flags).intersection(Self.chordModifiers)
            return true
        }

        // F-keys also carry `.function`; only the physical Globe press makes it a modifier.
        let flags = hyperized(heldGlobe ? flags.union(.function) : flags.subtracting(.function))
        let bareKey = flags.isDisjoint(with: [.command, .option, .control, .shift, .function])

        if mode == .field, bareKey, keyCode == kVK_Escape {
            hotKeys.recordingAction = nil
            return true
        }
        if mode == .field, bareKey, keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
            hotKeys.setTrigger(nil, at: index, for: action)
            hotKeys.recordingAction = nil
            return true
        }
        if bareKey, keyCode == kVK_Return, let pendingBare {
            self.pendingBare = nil
            commit(.combo(pendingBare), action: action, hotKeys: hotKeys)
            return true
        }
        pendingBare = nil
        guard let shortcut = KeyShortcut(keyCode: keyCode, modifierFlags: flags, allowBare: mode == .field)
        else {
            return mode == .field
        }
        if bareKey, !KeyShortcut.isFunctionKey(keyCode) {
            conflict = nil
            pendingBare = shortcut
            return true
        }
        commit(.combo(shortcut), action: action, hotKeys: hotKeys)
        return true
    }

    private func handleKeyUp(keyCode: Int) {
        guard isHyperKey(keyCode) else { return }
        hyperKeyDown = false
        heldModifiers = NSEvent.modifierFlags.intersection(Self.chordModifiers)
    }

    private func isHyperKey(_ keyCode: Int) -> Bool {
        guard let hyperRoute else { return false }
        return hyperRoute.modifier == nil && keyCode == hyperRoute.tapKeyCode
    }

    private func hyperized(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        guard let hyperRoute, let chord = KeyShortcut.displayedHyperChord(),
            hyperKeyDown || hyperRoute.modifier?.isHeld(in: UInt64(flags.rawValue)) == true
        else { return flags }
        let own = hyperRoute.key.ownFlag.map { NSEvent.ModifierFlags(rawValue: UInt($0.rawValue)) }
        return flags.subtracting(own ?? []).union(chord)
    }

    private func handleModifiers(
        _ flags: UInt, at timestamp: TimeInterval,
        action: HotKeyAction, hotKeys: HotKeyManager
    ) {
        let keys = ModifierKey.held(in: UInt64(flags), globeDown: heldGlobe)
        heldModifier = keys.count == 1 ? keys.first : nil
        guard let event = detector.handle(keys, at: timestamp) else { return }
        switch event {
        case .pressed(let key):
            if key != awaitingSecondModifier { cancelModifierCommit() }
        case .released(let key, let doubleTap, let held):
            cancelModifierCommit()
            // A lone tap or hold is too easy to make by accident while a listener stays open.
            if mode == .live {
                if doubleTap { commit(key.doublePress, action: action, hotKeys: hotKeys) }
                return
            }
            if doubleTap || held {
                commit(
                    doubleTap ? key.doublePress : key.singlePress,
                    action: action, hotKeys: hotKeys)
                return
            }
            awaitingSecondModifier = key
            modifierCommit = Task { [weak self, weak hotKeys] in
                try? await Task.sleep(for: ModifierKeyDetector.resolutionWindow)
                guard !Task.isCancelled, let self, let hotKeys else { return }
                modifierCommit = nil
                awaitingSecondModifier = nil
                commit(key.singlePress, action: action, hotKeys: hotKeys)
            }
        case .cancelled:
            cancelModifierCommit()
        }
    }

    private func cancelModifierCommit() {
        modifierCommit?.cancel()
        modifierCommit = nil
        awaitingSecondModifier = nil
    }

    private func commit(_ press: HotKeyPress, action: HotKeyAction, hotKeys: HotKeyManager) {
        let triggers = hotKeys.binding(for: action)?.triggers ?? []
        if mode == .live, triggers.contains(where: { $0.press == press }) {
            pressedCurrentBinding = true
            return
        }
        let trigger = HotKeyTrigger(
            press: press, apps: triggers.indices.contains(index) ? triggers[index].apps : [])
        if let owner = hotKeys.conflictOwner(
            of: trigger, at: index, of: action, includingExternal: mode == .live)
        {
            flashConflict(Conflict(press: press, owner: owner))
            return
        }
        hotKeys.setTrigger(trigger, at: index, for: action)
        if mode == .field { hotKeys.recordingAction = nil }
    }

    private func flashConflict(_ rejected: Conflict) {
        conflict = rejected
        conflictReset?.cancel()
        conflictReset = Task { [weak self] in
            try? await Task.sleep(for: Self.conflictDwell)
            guard !Task.isCancelled else { return }
            self?.conflict = nil
        }
    }
}
