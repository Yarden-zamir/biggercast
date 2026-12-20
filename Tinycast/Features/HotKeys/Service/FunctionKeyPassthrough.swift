import AppKit

/// Owns F1–F10 passthrough. See docs/features/hotkeys.md#function-key-passthrough.
@MainActor
@Observable
final class FunctionKeyPassthrough: HealthCheckable {
    enum Status: String, Codable, Equatable, Sendable {
        case off, active, needsAccessibility
    }

    private(set) var status: Status = .off

    @ObservationIgnored weak var healthTicker: HealthTicker?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let tap: FunctionKeyPassthroughTap
    @ObservationIgnored private let isTrusted: @MainActor () -> Bool
    @ObservationIgnored private var observers: [NotificationToken] = []
    @ObservationIgnored private var darwinObservers: [DarwinNotificationToken] = []
    @ObservationIgnored private var isTerminating = false

    init(
        settings: AppSettings, tap: FunctionKeyPassthroughTap = FunctionKeyPassthroughTap(),
        isTrusted: @escaping @MainActor () -> Bool = Permissions.isAccessibilityTrusted
    ) {
        self.settings = settings
        self.tap = tap
        self.isTrusted = isTrusted
        tap.onInstall = { [weak self] installed in self?.installed(installed) }
    }

    func start() {
        observeSettings()
        let workspace = NSWorkspace.shared.notificationCenter
        let local = NotificationCenter.default
        observers = [
            observe(workspace, NSWorkspace.didActivateApplicationNotification),
            observe(local, NSWindow.didBecomeKeyNotification),
            observe(local, NSWindow.didResignKeyNotification)
        ]
        darwinObservers = [
            DarwinNotificationToken("com.apple.coregraphics.eventTapRemoved") { [weak self] in
                self?.rebuild()
            },
            DarwinNotificationToken("com.apple.tcc.access.changed") { [weak self] in self?.apply() }
        ]
        apply()
    }

    /// The tap dies with the process, so quitting or crashing leaves every key as it was.
    func prepareForTermination() {
        isTerminating = true
        observers.removeAll()
        darwinObservers.removeAll()
        set(.off)
    }

    /// Idempotent: the switch, a permission change and a removed tap all converge here.
    func apply() {
        guard !isTerminating, settings.functionKeyPassthrough else { return set(.off) }
        // tccd announces a change before the grant reads back, so the ticker keeps asking.
        guard isTrusted() else { return set(.needsAccessibility) }
        // The status follows what the tap reports, so a refused tap never flickers to Active.
        tap.enable(frontmost: target, hyperChords: hyperChords)
    }

    func healthCheck() {
        apply()
    }

    /// Any app's tap going away posts this, so only a tap of ours that macOS disabled is rebuilt.
    private func rebuild() {
        guard status == .active, tap.isEnabled == false else { return }
        tap.disable()
        apply()
    }

    private func installed(_ installed: Bool) {
        guard !isTerminating, settings.functionKeyPassthrough else { return }
        guard installed else { return set(.needsAccessibility) }
        healthTicker?.unsubscribe(self)
        if status != .active { status = .active }
    }

    private func set(_ status: Status) {
        tap.disable()
        if status == .needsAccessibility {
            healthTicker?.subscribe(self)
        } else {
            healthTicker?.unsubscribe(self)
        }
        if self.status != status { self.status = status }
    }

    /// Tinycast's own panels don't activate the app, so a key one is the app that types.
    private var target: pid_t? {
        NSApp.keyWindow != nil
            ? ProcessInfo.processInfo.processIdentifier
            : NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    private var hyperChords: Set<UInt64> {
        var chords: Set<UInt64> = [FunctionKeyRouter.modifiers.rawValue]
        if settings.hyperKey != .none, !settings.hyperKeyIncludesShift {
            chords.insert(FunctionKeyRouter.modifiers.subtracting(.maskShift).rawValue)
        }
        return chords
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) -> NotificationToken {
        NotificationToken(
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.status == .active else { return }
                    self.tap.setFrontmost(self.target)
                }
            }, center: center)
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.functionKeyPassthrough
            _ = settings.hyperKey
            _ = settings.hyperKeyIncludesShift
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isTerminating else { return }
                self.observeSettings()
                self.apply()
            }
        }
    }
}
