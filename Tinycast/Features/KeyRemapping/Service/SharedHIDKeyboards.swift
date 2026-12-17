import Foundation

/// One HID client for every remap target, so a reconnect is read once per keyboard.
@MainActor
final class SharedHIDKeyboards {
    private lazy var system: HIDEventSystem? = HIDEventSystem()
    private var views: [WeakView] = []
    private var isWatching = false

    var keyboards: [HIDEventSystem.Keyboard] { system?.keyboards ?? [] }

    func activeMappings() -> [UInt64: [HIDKeyMapping]] { system?.activeMappings() ?? [:] }

    /// Nil when this macOS lacks the HID SPI, which the remapper reports as a failed write.
    func makeView() -> View? {
        guard system != nil else { return nil }
        return View(owner: self)
    }

    fileprivate func watch(_ view: View) {
        views.removeAll { $0.view == nil }
        views.append(WeakView(view: view))
        guard !isWatching, let system else { return }
        isWatching = true
        system.onKeyboardConnected = { [weak self] keyboard in
            for view in self?.views.compactMap(\.view) ?? [] { view.onKeyboardConnected?(keyboard) }
        }
        system.watchConnections()
    }

    private struct WeakView {
        weak var view: View?
    }

    @MainActor
    final class View: KeyboardMappingSystem {
        var onKeyboardConnected: ((HIDEventSystem.Keyboard) -> Void)?
        private let owner: SharedHIDKeyboards

        fileprivate init(owner: SharedHIDKeyboards) {
            self.owner = owner
        }

        var keyboards: [HIDEventSystem.Keyboard] { owner.keyboards }

        func keyMappings(of keyboard: HIDEventSystem.Keyboard) -> [HIDKeyMapping] {
            owner.system?.keyMappings(of: keyboard) ?? []
        }

        func setKeyMappings(_ mappings: [HIDKeyMapping], on keyboard: HIDEventSystem.Keyboard) -> Bool {
            owner.system?.setKeyMappings(mappings, on: keyboard) ?? false
        }

        func watchConnections() {
            owner.watch(self)
        }
    }
}
