import Foundation

/// One system-wide chord and what each way of pressing it runs.
@MainActor
final class ComboRegistration {
    struct Plan: Equatable {
        let shortcut: KeyShortcut
        var actions: [PressStyle: HotKeyAction]
    }

    let id: String
    let plan: Plan
    private let perform: (HotKeyAction) -> Void
    /// Nil when only a plain press is bound, which runs on every key-down Carbon reports.
    private let timer: PressTimer?

    init(id: String, plan: Plan, perform: @escaping (HotKeyAction) -> Void) {
        self.id = id
        self.plan = plan
        self.perform = perform
        let actions = plan.actions
        timer =
            Set(actions.keys) == [.single]
            ? nil
            : PressTimer(styles: Set(actions.keys), firesOnPress: true) { style in
                if let action = actions[style] { perform(action) }
            }
    }

    var needsRelease: Bool { timer != nil }

    func press() {
        if let timer {
            timer.press()
        } else if let action = plan.actions[.single] {
            perform(action)
        }
    }

    func release() { timer?.release() }

    /// Its release may never arrive now, so a press in progress must not count or hold.
    func reset() { timer?.reset() }
}
