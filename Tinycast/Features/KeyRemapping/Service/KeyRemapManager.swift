import AppKit

/// Owns the user's key remaps. See docs/features/key-remapping.md.
@MainActor
@Observable
final class KeyRemapManager: HealthCheckable {
    private(set) var report = KeyRemapReport()

    /// The keys the Hyper Key uses or still has mapped; a remap never writes over them.
    @ObservationIgnored var hyperKeySources: () -> Set<UInt64> = { [] }
    /// Key codes Tinycast's own shortcuts use, which no tap-or-hold key may borrow.
    @ObservationIgnored var shortcutKeyCodes: () -> Set<Int> = { [] }
    @ObservationIgnored weak var healthTicker: HealthTicker? {
        didSet { tapOrHold.healthTicker = healthTicker }
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let tapOrHold = TapOrHoldController()
    @ObservationIgnored private let hardware = SharedHIDKeyboards()
    @ObservationIgnored private let instanceLock = RemapInstanceLock(
        url: .temporaryDirectory.appending(path: "com.tinycast.key-remap.lock"))
    @ObservationIgnored private var remappers: [KeyRemapPlan.Target: Remapper] = [:]
    @ObservationIgnored private var plan = KeyRemapPlan([], reserved: [])
    @ObservationIgnored private var reserved: Set<UInt64> = []
    @ObservationIgnored private var hasLoadedJournals = false
    @ObservationIgnored private var observers: [NotificationToken] = []
    @ObservationIgnored private var isSessionActive = true
    @ObservationIgnored private var isTerminating = false

    private typealias Remapper = KeyboardRemapper<SharedHIDKeyboards.View>

    init(settings: AppSettings, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.defaults = defaults
    }

    // Settings must see the original key even when its current destination is another modifier.
    var recordingPhysicalKey = false {
        didSet { if recordingPhysicalKey != oldValue { apply() } }
    }

    func start() {
        tapOrHold.onAvailabilityChange = { [weak self] in self?.apply() }
        observeSettings()
        observeSession()
        apply()
    }

    /// HID mappings outlive the process, so every key goes back before exiting.
    func prepareForTermination() {
        isTerminating = true
        observers.removeAll()
        release()
    }

    /// Hyper applies on every wake, unlock and retry; only a change to its keys concerns remaps.
    func hyperKeyChanged() {
        guard hyperKeySources() != reserved else { return }
        apply()
    }

    /// Idempotent: settings, the Hyper Key and session changes all converge here.
    func apply() {
        guard !isTerminating else { return }
        if recordingPhysicalKey { return release(.recording) }
        loadJournals()
        reserved = hyperKeySources()
        // Planned while off too, so a conflict shows before the switch writes anything.
        let shortcuts = shortcutKeyCodes().compactMap { RemapKey.recorded($0)?.usage }
        plan = KeyRemapPlan(settings.keyRemaps, reserved: reserved, shortcuts: Set(shortcuts))
        guard settings.keyRemappingEnabled, !plan.mappings.isEmpty else { return release(.off) }
        guard isSessionActive else { return release(.paused) }
        guard instanceLock.acquire() else {
            let name =
                instanceLock.holder().flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
                ?? "Tinycast"
            healthTicker?.subscribe(self)
            return publish(.blocked(appName: name))
        }
        // The tap runs before a carrier is mapped and until the last is gone, so none arrives raw.
        let carriers = plan.carriers
        if !carriers.isEmpty, !tapOrHold.activate(carriers) { plan = plan.sendingTapsOnly() }
        // Every target is written; one that took its mapping keeps the feature active.
        let updates = plan.mappings.map { remapper(for: $0.key).apply($0.value) }
        clear(keeping: plan.mappings)
        if carriers.isEmpty { tapOrHold.deactivate() }
        if updates.contains(.unconfirmed) {
            healthTicker?.subscribe(self)
        } else {
            healthTicker?.unsubscribe(self)
        }
        publish(updates.isEmpty || updates.contains { $0 != .failed } ? .active : .unavailable)
    }

    /// A blocked copy waits for the lock; an unconfirmed write gets one recheck, as Hyper's does.
    func healthCheck() {
        guard report.status == .active else { return apply() }
        healthTicker?.unsubscribe(self)
        for target in plan.mappings.keys { remappers[target]?.retryUnconfirmed() }
        publish(.active)
    }

    /// Re-reads the keyboards for Settings without writing to any of them.
    func refreshReport() {
        publish(report.status)
    }

    // MARK: - Remappers

    /// Before any write, so Hyper never journals a crash's leftover remap as the original.
    private func loadJournals() {
        guard !hasLoadedJournals else { return }
        hasLoadedJournals = true
        for key in defaults.dictionaryRepresentation().keys {
            if let target = KeyRemapPlan.Target(recoveryKey: key) { _ = remapper(for: target) }
        }
    }

    private func remapper(for target: KeyRemapPlan.Target) -> Remapper {
        if let remapper = remappers[target] { return remapper }
        let hardware = hardware
        let remapper = Remapper(
            defaults: defaults, recoveryKey: target.recoveryKey, instanceLock: instanceLock,
            includes: { Self.keyboard($0, isIn: target.keyboards) },
            makeSystem: { hardware.makeView() })
        remapper.onKeyboardConnected = { [weak self] in self?.refreshReport() }
        remappers[target] = remapper
        return remapper
    }

    /// Karabiner's virtual keyboard carries what Karabiner already remapped, so it is in neither class.
    private static func keyboard(_ keyboard: HIDEventSystem.Keyboard, isIn keyboards: KeyboardClass) -> Bool {
        guard !HyperKeyConflictPolicy.isKarabinerVirtualKeyboard(named: keyboard.name) else { return false }
        return keyboard.isBuiltIn == (keyboards == .builtIn)
    }

    /// A target whose cleanup is still pending keeps its remapper, which retries on reconnect.
    private func clear(keeping wanted: [KeyRemapPlan.Target: HIDKeyMapping]) {
        for (target, remapper) in remappers where wanted[target] == nil {
            remapper.apply(nil)
            if defaults.object(forKey: target.recoveryKey) == nil { remappers[target] = nil }
        }
    }

    private func release(_ status: KeyRemapReport.Status = .off) {
        clear(keeping: [:])
        tapOrHold.deactivate()
        instanceLock.release()
        healthTicker?.unsubscribe(self)
        publish(status)
    }

    // MARK: - Report

    private func publish(_ status: KeyRemapReport.Status) {
        var report = KeyRemapReport(status: status, issues: plan.issues)
        if status == .active {
            report.holdBlocker = tapOrHold.blocker
            let active = hardware.activeMappings()
            let keyboards = hardware.keyboards
            for (target, index) in plan.owners where plan.mappings[target] != nil {
                guard let remapper = remappers[target] else { continue }
                guard let mapping = plan.mappings[target] else { continue }
                for keyboard in keyboards where Self.keyboard(keyboard, isIn: target.keyboards) {
                    guard let applied = active[keyboard.registryID] else {
                        report.unverifiable.insert(index)
                        continue
                    }
                    if applied.contains(mapping) {
                        report.keyboards[index, default: []].append(keyboard.name)
                    } else {
                        report.unconfirmed.insert(index)
                    }
                }
                report.takenOver[index, default: []].append(contentsOf: remapper.overriddenKeyboardNames)
            }
            report.takenOver = report.takenOver.filter { !$0.value.isEmpty }
        }
        if !report.unconfirmed.isEmpty || status == .unavailable {
            report.needsInputMonitoring = !Permissions.hasInputMonitoring()
        }
        // Read only once someone uses the feature, so an unused one opens no HID client.
        report.karabinerRunning =
            !settings.keyRemaps.isEmpty
            && hardware.keyboards.contains {
                HyperKeyConflictPolicy.isKarabinerVirtualKeyboard(named: $0.name)
            }
        if self.report != report { self.report = report }
    }

    // MARK: - Observation

    /// Fires synchronously on main before the write lands, so the task re-arms, then applies.
    private func observeSettings() {
        withObservationTracking {
            _ = settings.keyRemappingEnabled
            _ = settings.keyRemaps
            if settings.keyRemaps.contains(where: { $0.hold != nil }) { _ = shortcutKeyCodes() }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isTerminating else { return }
                self.observeSettings()
                self.apply()
            }
        }
    }

    /// HID mappings are system-wide, so another user's session must get its keys back.
    private func observeSession() {
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            (NSWorkspace.sessionDidResignActiveNotification, false),
            (NSWorkspace.sessionDidBecomeActiveNotification, true)
        ].map { name, isActive in
            NotificationToken(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isSessionActive = isActive
                        self?.apply()
                    }
                }, center: center)
        }
    }
}
