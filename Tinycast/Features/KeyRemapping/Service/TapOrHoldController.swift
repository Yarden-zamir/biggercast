import AppKit

protocol TapOrHoldTapping: AnyObject, Sendable {
    var isEnabled: Bool { get }
    func configure(_ routes: [Int: TapOrHoldKey])
    func cancelHolds()
    func stop()
}

/// Runs the tap-or-hold tap and says whether it can see keys now. Idle until a remap needs it.
@MainActor
final class TapOrHoldController: HealthCheckable {
    @MainActor
    struct System {
        var isTrusted: () -> Bool = { Permissions.isAccessibilityTrusted() }
        var installTap: () -> (any TapOrHoldTapping)? = { TapOrHoldTap.install() }
        var secureInput: () -> SecureInputMonitor? = { SecureInputMonitor() }
    }

    enum PauseReason {
        case asleep, screenLocked
    }

    /// The mappings must be written again, with carriers or without.
    var onAvailabilityChange: (() -> Void)?
    weak var healthTicker: HealthTicker?
    private(set) var blocker: TapOrHoldBlocker?

    private let system: System
    private var tap: (any TapOrHoldTapping)?
    private var isActive = false
    private var secureInput: SecureInputMonitor?
    private var isSecureInputOn = false
    private var pauses: Set<PauseReason> = []
    private var observers: [NotificationToken] = []

    init(system: System = System()) {
        self.system = system
    }

    isolated deinit {
        tap?.stop()
    }

    /// True when carriers may be mapped: a live tap turns each into its key. By carrier usage.
    func activate(_ carriers: [UInt64: TapOrHoldKey]) -> Bool {
        if !isActive { observe() }
        if tap == nil, system.isTrusted() { tap = system.installTap() }
        guard let tap else {
            blocker = .needsAccessibility
            return false
        }
        var routes: [Int: TapOrHoldKey] = [:]
        for (usage, key) in carriers {
            if let code = RemapKey.withUsage(usage)?.virtualKeyCode { routes[code] = key }
        }
        tap.configure(routes)
        blocker = isSecureInputOn ? .secureInput : pauses.isEmpty ? nil : .paused
        // The keyboard is about to stop sending carriers, so a held one would never be released.
        if blocker != nil { tap.cancelHolds() }
        return blocker == nil
    }

    /// Called once no keyboard sends a carrier any more.
    func deactivate() {
        guard isActive else { return }
        isActive = false
        healthTicker?.unsubscribe(self)
        observers = []
        secureInput = nil
        isSecureInputOn = false
        pauses = []
        tap?.stop()
        tap = nil
        blocker = nil
    }

    /// Without its tap a carrier is a dead key, so a lost grant is noticed within a second.
    func healthCheck() {
        if let tap {
            guard !tap.isEnabled else { return }
            tap.stop()
            self.tap = nil
        } else if !system.isTrusted() {
            return
        }
        onAvailabilityChange?()
    }

    /// Inside Secure Input the tap sees no keys, so the keyboard itself must send the tap key.
    func secureInputChanged(_ isOn: Bool) {
        guard isOn != isSecureInputOn else { return }
        isSecureInputOn = isOn
        onAvailabilityChange?()
    }

    func setPaused(_ paused: Bool, _ reason: PauseReason) {
        guard pauses.contains(reason) != paused else { return }
        if paused { pauses.insert(reason) } else { pauses.remove(reason) }
        onAvailabilityChange?()
    }

    private func observe() {
        isActive = true
        healthTicker?.subscribe(self)
        secureInput = system.secureInput()
        secureInput?.start()
        isSecureInputOn = secureInput?.isActive ?? false
        // Assigned after `start`, which reports at once and would re-enter `activate`.
        secureInput?.onChange = { [weak self] in self?.secureInputChanged($0) }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observers = [
            observe(workspace, NSWorkspace.willSleepNotification, .asleep, paused: true),
            observe(workspace, NSWorkspace.didWakeNotification, .asleep, paused: false),
            observe(distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked, paused: true),
            observe(
                distributed, Notification.Name("com.apple.screenIsUnlocked"), .screenLocked, paused: false)
        ]
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, _ reason: PauseReason, paused: Bool
    ) -> NotificationToken {
        NotificationToken(
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPaused(paused, reason) }
            }, center: center)
    }
}
