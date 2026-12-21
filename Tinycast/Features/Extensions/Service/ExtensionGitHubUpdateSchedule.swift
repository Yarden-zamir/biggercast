import Foundation

/// The opt-in daily check for GitHub extension updates. See docs/features/extensions.md#updates.
@MainActor
final class ExtensionGitHubUpdateSchedule {
    static let interval: TimeInterval = 24 * 60 * 60
    /// Never in the login rush, whatever the last check's age.
    static let startupDelay: TimeInterval = 60

    /// Checks, then returns what is newly behind; an empty set announces nothing.
    struct Hooks {
        var check: @MainActor () async -> Set<String>
        var lastCheck: @MainActor () -> Date?
        var recordCheck: @MainActor (Date) -> Void
        var announce: @MainActor (Set<String>) -> Void
    }

    private let settings: AppSettings
    private let hooks: Hooks
    private let now: @MainActor () -> Date
    private let wait: @MainActor (TimeInterval) async throws -> Void
    private var task: Task<Void, Never>?
    private var isStopped = false

    init(
        settings: AppSettings, hooks: Hooks, now: @escaping @MainActor () -> Date = Date.init,
        wait: @escaping @MainActor (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0), tolerance: .seconds(60))
        }
    ) {
        self.settings = settings
        self.hooks = hooks
        self.now = now
        self.wait = wait
    }

    var isRunning: Bool { task != nil }

    static func nextCheck(after last: Date?, now: Date) -> Date {
        max(last.map { $0.addingTimeInterval(interval) } ?? now, now.addingTimeInterval(startupDelay))
    }

    func start() {
        observeSettings()
        apply()
    }

    func stop() {
        isStopped = true
        task?.cancel()
        task = nil
    }

    /// Runs only while both switches are on; turning either off cancels a wait in progress.
    func apply() {
        let wanted = !isStopped && settings.extensionsEnabled && settings.extensionsCheckGitHubUpdates
        guard wanted != isRunning else { return }
        if wanted {
            task = Task { [weak self] in await self?.run() }
        } else {
            task?.cancel()
            task = nil
        }
    }

    private func run() async {
        while !Task.isCancelled {
            let due = Self.nextCheck(after: hooks.lastCheck(), now: now())
            let delay = due.timeIntervalSince(now())
            if delay > 0 {
                do { try await wait(delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let found = await hooks.check()
            guard !Task.isCancelled else { return }
            hooks.recordCheck(now())
            if !found.isEmpty { hooks.announce(found) }
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.extensionsEnabled
            _ = settings.extensionsCheckGitHubUpdates
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isStopped else { return }
                self.observeSettings()
                self.apply()
            }
        }
    }
}
