import Foundation

/// Runs one key's `PressCounter`: feeds it the clock and keeps the one timer it can wait on.
@MainActor
final class PressTimer {
    private var counter: PressCounter
    private var wait: Task<Void, Never>?
    private let onFire: (PressStyle) -> Void

    init(styles: Set<PressStyle>, firesOnPress: Bool, onFire: @escaping (PressStyle) -> Void) {
        counter = PressCounter(styles: styles, firesOnPress: firesOnPress)
        self.onFire = onFire
    }

    isolated deinit { wait?.cancel() }

    // `systemUptime` is monotonic, so a wall-clock adjustment can't turn a tap into a hold.
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func press() { handle(counter.press(at: now)) }

    func release() { handle(counter.release(at: now)) }

    func reset() {
        wait?.cancel()
        wait = nil
        counter.reset()
    }

    private func handle(_ outcome: PressCounter.Outcome) {
        wait?.cancel()
        wait = nil
        switch outcome {
        case .none: break
        case .fire(let style): onFire(style)
        case .wait(let moment):
            wait = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .seconds(max(moment - now, 0)))
                guard !Task.isCancelled else { return }
                handle(counter.timeout(at: max(now, moment)))
            }
        }
    }
}
