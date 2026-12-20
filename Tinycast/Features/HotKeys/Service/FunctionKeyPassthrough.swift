import AppKit

/// Owns F1–F10 passthrough. See docs/features/hotkeys.md#function-key-passthrough.
@MainActor
@Observable
final class FunctionKeyPassthrough {
    enum Status: String, Codable, Equatable, Sendable {
        case off, active, needsAccessibility
    }

    private(set) var status: Status = .off

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let tap: FunctionKeyPassthroughTap
    @ObservationIgnored private let isTrusted: @MainActor () -> Bool
    @ObservationIgnored private var observers: [NotificationToken] = []
    @ObservationIgnored private var darwinObservers: [DarwinNotificationToken] = []
    @ObservationIgnored private var permissionRetry: Task<Void, Never>?
    @ObservationIgnored private var isTerminating = false

    init(
        settings: AppSettings, tap: FunctionKeyPassthroughTap = FunctionKeyPassthroughTap(),
        isTrusted: @escaping @MainActor () -> Bool = Permissions.isAccessibilityTrusted
    ) {
        self.settings = settings
        self.tap = tap
        self.isTrusted = isTrusted
    }

    func start() {
        observeSettings()
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { [weak self] note in
                    let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                        .processIdentifier
                    MainActor.assumeIsolated { self?.tap.setFrontmost(pid) }
                }, center: center)
        ]
        darwinObservers = [
            DarwinNotificationToken("com.apple.coregraphics.eventTapRemoved") { [weak self] in
                self?.rebuild()
            },
            DarwinNotificationToken("com.apple.tcc.access.changed") { [weak self] in
                self?.permissionsChanged()
            }
        ]
        apply()
    }

    /// The tap dies with the process, so quitting or crashing leaves every key as it was.
    func prepareForTermination() {
        isTerminating = true
        permissionRetry?.cancel()
        observers.removeAll()
        darwinObservers.removeAll()
        tap.disable()
    }

    /// Idempotent: the switch, a permission change and a removed tap all converge here.
    func apply() {
        guard !isTerminating, settings.functionKeyPassthrough else { return set(.off) }
        guard isTrusted() else { return set(.needsAccessibility) }
        tap.enable(frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        if status != .active { status = .active }
    }

    /// macOS drops a tap whose grant is revoked, so rebuilding also re-checks the grant.
    private func rebuild() {
        guard status == .active else { return }
        tap.disable()
        apply()
    }

    private func set(_ status: Status) {
        tap.disable()
        if self.status != status { self.status = status }
    }

    /// tccd announces a change before the new grant reads back, so the retry waits a beat.
    private func permissionsChanged() {
        guard !isTerminating else { return }
        permissionRetry?.cancel()
        permissionRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.apply()
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.functionKeyPassthrough
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isTerminating else { return }
                self.observeSettings()
                self.apply()
            }
        }
    }
}
