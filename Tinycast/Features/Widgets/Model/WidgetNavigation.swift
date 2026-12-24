import Foundation

struct WidgetNavigation: Equatable {
    let slots: [WidgetLayout.Slot]
    var isPoppedToRoot = false

    static func canEnter(
        query: String, hasWidgets: Bool, bare: Bool, repeated: Bool, shortcutSelected: Bool
    ) -> Bool {
        query.isEmpty && hasWidgets && bare && !repeated && !shortcutSelected
    }

    static func landing(hasWidgets: Bool, count: Int) -> Int {
        hasWidgets && count > 1 ? 1 : 0
    }

    var firstResult: Int { slots.isEmpty ? 0 : 1 }

    func selection(after previous: Self, at index: Int, count: Int) -> Int {
        if previous.isPoppedToRoot { return Self.landing(hasWidgets: !slots.isEmpty, count: count) }
        guard count > 0 else { return 0 }
        if index < previous.firstResult { return 0 }
        return min(firstResult + index - previous.firstResult, count - 1)
    }

    func card(after previous: Self, selected: LauncherWidget?) -> LauncherWidget? {
        guard let selected = selected ?? previous.slots.first?.kind, !slots.isEmpty else { return nil }
        if slots.contains(where: { $0.kind == selected }) { return selected }
        let old = previous.slots.firstIndex { $0.kind == selected } ?? 0
        return slots[min(old, slots.count - 1)].kind
    }
}
