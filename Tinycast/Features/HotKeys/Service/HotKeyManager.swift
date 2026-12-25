import AppKit

/// Owns every binding: persistence, registration with both engines, conflicts and dispatch.
@MainActor
@Observable
final class HotKeyManager {
    var onTogglePalette: (() -> Void)?
    /// The launcher's own command funnel, so a shortcut and a palette row run the same thing.
    var onRunCommand: ((CommandID) -> Void)?
    var onRunCustomCommand: ((UUID) -> Void)?
    var onRunSystemAction: ((SystemAction.ID) -> Void)?
    var onRunWindowCommand: ((WindowCommand.ID) -> Void)?
    var onRunWindowLayout: ((UUID) -> Void)?
    var onEnterRoom: ((UUID) -> Void)?
    var onRunCustomWindowSize: ((UUID) -> Void)?
    var onOpenQuicklink: ((UUID) -> Void)?
    var onRunAppleShortcut: ((UUID) -> Void)?
    var onExpandSnippet: ((StoredSnippet.ID) -> Void)?
    var onRunExtensionCommand: ((String) -> Void)?
    /// Names what only the stores know; the fixed catalogs resolve here. Set in `AppCore.start()`.
    var displayName: ((HotKeyAction) -> String?)?
    /// Whether the action's category, feature and item are switched on. Set in `AppCore.start()`.
    var allowsAction: ((HotKeyAction) -> Bool)?
    var onBindingEdit: ((HotKeyAction, HotKeyBinding?) -> Void)?

    private struct Recording: Equatable {
        let action: HotKeyAction?
        /// Which of the action's triggers is captured; one past the last adds a trigger.
        var index = 0
        let mode: ShortcutCaptureSession.Mode
        var physicalID: UUID?
    }

    /// The recorder currently capturing, which also pauses both engines.
    var recordingAction: HotKeyAction? {
        get { recording?.action }
        set { recording = newValue.map { Recording(action: $0, mode: .field) } }
    }

    var recordingIndex: Int? { recording?.action == nil ? nil : recording?.index }

    func startRecording(_ action: HotKeyAction, at index: Int) {
        recording = Recording(action: action, index: index, mode: .field)
    }

    // Fork: physical capture uses the same exclusive session without inventing a launch action.
    var physicalRecording: UUID? { recording?.physicalID }
    @ObservationIgnored private var acceptPhysical: ((RemapKey) -> Bool)?

    func recordPhysical(_ id: UUID, accept: @escaping (RemapKey) -> Bool) {
        acceptPhysical = accept
        recording = Recording(action: nil, mode: .field, physicalID: id)
    }

    func finishPhysical(_ key: RemapKey) -> Bool {
        guard physicalRecording != nil, acceptPhysical?(key) == true else { return false }
        recording = nil
        return true
    }

    private var recording: Recording? {
        didSet {
            guard recording != oldValue else { return }
            if recording?.physicalID == nil { acceptPhysical = nil }
            applyPause()
            if let recording {
                capture.start(
                    action: recording.action, index: recording.index, mode: recording.mode, hotKeys: self)
            } else {
                capture.stop()
            }
        }
    }

    /// Settings records in its own process, where nothing is registered to pause.
    var isRecordingInSettings = false {
        didSet {
            guard isRecordingInSettings != oldValue else { return }
            applyPause()
        }
    }

    var isRecording: Bool { recording != nil || isRecordingInSettings }

    let modifierTapMonitor: ModifierTapMonitor
    let capture = ShortcutCaptureSession()

    private let defaults: UserDefaults
    private let center: any HotKeyRegistering
    /// False until `activate()`: a role that only edits bindings never registers one.
    private var isActive = false
    private var modifierTaps: [HotKeyPress: HotKeyAction] = [:]
    private var combos: [String: ComboRegistration] = [:]
    /// Decides which triggers limited to some apps are live.
    private var frontmostApp: String?
    @ObservationIgnored private var frontmostObserver: NotificationToken?
    /// Include Shift for the chord whose combos also answer to ⌃+key; nil when none should.
    private var secureInputEquivalentsIncludeShift: Bool?
    private var secureInputEquivalentIDs: [String] = []
    private var secureInputReplacedIDs: [String] = []
    private var secureInputPressed: [String: ComboRegistration] = [:]
    private var secureInputHint: KeyShortcut?
    private static let secureInputHintID = "secureInputHint"
    private var bindings: [HotKeyAction: HotKeyBinding] = [:]
    /// Part of `AppIndex`'s cache key: a bound entry leaves the launcher's Suggestions.
    private(set) var revision = 0
    @ObservationIgnored private var candidateActionsCache: [HotKeyAction]?
    // Reused: the startup load decodes once per candidate action.
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private let boundKey = "boundAppBundleIDs"
    private let boundPaneKey = "boundPaneBundleIDs"
    private let boundCustomCommandKey = "boundCustomCommandIDs"
    private let boundQuicklinkKey = "boundQuicklinkIDs"
    private let boundWindowLayoutKey = "boundWindowLayoutIDs"
    private let boundWindowRoomKey = "boundWindowRoomIDs"
    private let boundCustomWindowSizeKey = "boundCustomWindowSizeIDs"
    private let boundAppleShortcutKey = "boundAppleShortcutIDs"
    private let boundSnippetKey = "boundSnippetIDs"
    private let boundExtensionCommandKey = "boundExtensionCommandEntryIDs"

    init(
        defaults: UserDefaults = .standard, center: any HotKeyRegistering = HotKeyCenter(),
        modifierTapMonitor: ModifierTapMonitor = ModifierTapMonitor()
    ) {
        self.defaults = defaults
        self.center = center
        self.modifierTapMonitor = modifierTapMonitor
    }

    func load(
        customCommandIDs: Set<UUID>, quicklinkIDs: Set<UUID>, windowLayoutIDs: Set<UUID>,
        windowRoomIDs: Set<UUID>, customWindowSizeIDs: Set<UUID>
    ) {
        prune(key: boundCustomCommandKey, live: customCommandIDs) { .customCommand(id: $0) }
        prune(key: boundQuicklinkKey, live: quicklinkIDs) { .quicklink(id: $0) }
        prune(key: boundWindowLayoutKey, live: windowLayoutIDs) { .windowLayout(id: $0) }
        prune(key: boundWindowRoomKey, live: windowRoomIDs) { .windowRoom(id: $0) }
        prune(key: boundCustomWindowSizeKey, live: customWindowSizeIDs) {
            .customWindowSize(id: $0)
        }
        // After the prunes, so a dropped record can't survive in memory this session.
        for action in candidateActions { bindings[action] = storedBinding(for: action) }
        revision &+= 1
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        observeFrontmostApp()
        syncCombos()

        modifierTapMonitor.onTrigger = { [weak self] press in
            guard let self, let action = modifierTaps[press] else { return }
            perform(action)
        }
        modifierTapMonitor.start()
        syncModifierTaps()
    }

    /// Never pruned at launch: not-installed-yet and gone are indistinguishable there.
    var boundExtensionCommandEntryIDs: [String] {
        defaults.stringArray(forKey: boundExtensionCommandKey) ?? []
    }

    /// Bundle IDs holding a per-app hotkey, so `start()` knows which records to load.
    var boundBundleIDs: [String] {
        defaults.stringArray(forKey: boundKey) ?? []
    }

    var boundPaneBundleIDs: [String] {
        defaults.stringArray(forKey: boundPaneKey) ?? []
    }

    /// Custom-command UUIDs with a binding, indexed separately so startup can re-register them.
    var boundCustomCommandIDs: [UUID] { boundIDs(key: boundCustomCommandKey) }

    var boundQuicklinkIDs: [UUID] { boundIDs(key: boundQuicklinkKey) }

    /// Window-layout UUIDs with a binding; authored records, so they need an index of their own.
    var boundWindowLayoutIDs: [UUID] { boundIDs(key: boundWindowLayoutKey) }

    var boundWindowRoomIDs: [UUID] { boundIDs(key: boundWindowRoomKey) }

    var boundCustomWindowSizeIDs: [UUID] { boundIDs(key: boundCustomWindowSizeKey) }

    /// Pruned by `AppleShortcutCoordinator` after a successful read, never here at launch.
    var boundAppleShortcutIDs: [UUID] { boundIDs(key: boundAppleShortcutKey) }

    /// Swept by `removeSnippetBindings` on each load, never at launch: the store may be off.
    var boundSnippetIDs: [StoredSnippet.ID] {
        defaults.stringArray(forKey: boundSnippetKey) ?? []
    }

    /// A deleted app takes its Settings row with it, so nothing else could ever clear its binding.
    func removeAppBindings(where isUninstalled: (String) -> Bool) {
        for bundleID in boundBundleIDs where isUninstalled(bundleID) {
            let action = HotKeyAction.app(bundleID: bundleID)
            if recordingAction == action { recordingAction = nil }
            setBinding(nil, for: action)
        }
    }

    /// Covers a file deleted or renamed outside Tinycast, which no Settings row is left to clear.
    func removeSnippetBindings(keeping liveIDs: Set<StoredSnippet.ID>) {
        for id in boundSnippetIDs where !liveIDs.contains(id) {
            let action = HotKeyAction.snippet(id: id)
            if recordingAction == action { recordingAction = nil }
            setBinding(nil, for: action)
        }
    }

    func binding(for action: HotKeyAction) -> HotKeyBinding? { bindings[action] }

    var boundKeyCodes: Set<Int> {
        Set(bindings.values.flatMap(\.triggers).compactMap { $0.press.shortcut?.carbonKeyCode })
    }

    /// Onboarding's listener: it stays open across commits until `recordingAction` is cleared.
    func startListening(for action: HotKeyAction) {
        recording = Recording(action: action, mode: .live)
    }

    /// Adopts bindings another process stored, re-registering only the ones that moved.
    func reloadBindings() {
        candidateActionsCache = nil
        let changed = Set(candidateActions).union(bindings.keys).filter {
            storedBinding(for: $0) != bindings[$0]
        }
        guard !changed.isEmpty else { return }
        var touchesModifierTaps = false
        for action in changed {
            let binding = storedBinding(for: action)
            if recordingAction == action { recordingAction = nil }
            touchesModifierTaps =
                touchesModifierTaps || bindings[action]?.usesModifierTapMonitor == true
                || binding?.usesModifierTapMonitor == true
            bindings[action] = binding
        }
        revision &+= 1
        syncCombos()
        if touchesModifierTaps { syncModifierTaps() }
    }

    private func storedBinding(for action: HotKeyAction) -> HotKeyBinding? {
        guard
            let json = defaults.string(forKey: action.defaultsKey),
            let data = json.data(using: .utf8)
        else { return nil }
        return try? decoder.decode(HotKeyBinding.self, from: data)
    }

    func setBinding(_ binding: HotKeyBinding?, for action: HotKeyAction) {
        if let onBindingEdit {
            onBindingEdit(action, binding)
            return
        }
        let previous = bindings[action]
        if let binding,
            let data = try? encoder.encode(binding),
            let json = String(data: data, encoding: .utf8)
        {
            bindings[action] = binding
            defaults.set(json, forKey: action.defaultsKey)
        } else {
            bindings[action] = nil
            defaults.removeObject(forKey: action.defaultsKey)
        }
        revision &+= 1

        switch action {
        case .app(let bundleID):
            index(bundleID, bound: binding != nil, key: boundKey)
        case .settingsPane(let bundleID):
            index(bundleID, bound: binding != nil, key: boundPaneKey)
        case .customCommand(let id):
            index(id, bound: binding != nil, key: boundCustomCommandKey)
        case .quicklink(let id):
            index(id, bound: binding != nil, key: boundQuicklinkKey)
        case .windowLayout(let id):
            index(id, bound: binding != nil, key: boundWindowLayoutKey)
        case .windowRoom(let id):
            index(id, bound: binding != nil, key: boundWindowRoomKey)
        case .customWindowSize(let id):
            index(id, bound: binding != nil, key: boundCustomWindowSizeKey)
        case .appleShortcut(let id):
            index(id, bound: binding != nil, key: boundAppleShortcutKey)
        case .snippet(let id):
            index(id, bound: binding != nil, key: boundSnippetKey)
        case .extensionCommand(let entryID):
            index(entryID, bound: binding != nil, key: boundExtensionCommandKey)
        case .togglePalette, .command, .systemAction, .windowCommand:
            break
        }
        candidateActionsCache = nil
        // A rebuild walks every candidate; only a modifier-only binding changes this map.
        if previous?.usesModifierTapMonitor == true || binding?.usesModifierTapMonitor == true {
            syncModifierTaps()
        }
        syncCombos()
    }

    /// Changes one trigger of an action: nil removes it, and one past the last adds it.
    func setTrigger(_ trigger: HotKeyTrigger?, at index: Int, for action: HotKeyAction) {
        let current = bindings[action]
        setBinding(
            current == nil
                ? trigger.flatMap { HotKeyBinding([$0]) } : current?.replacing(at: index, with: trigger),
            for: action)
    }

    // MARK: - Secure Input

    /// Secure Input hides the Hyper chord from every tap, so its combos also register with ⌃.
    func setSecureInputEquivalents(includesShift: Bool?) {
        guard includesShift != secureInputEquivalentsIncludeShift else { return }
        secureInputEquivalentsIncludeShift = includesShift
        syncSecureInputEquivalents()
    }

    func setSecureInputHint(_ shortcut: KeyShortcut?, onPress: @escaping () -> Void) {
        guard shortcut != secureInputHint else { return }
        secureInputHint = shortcut
        center.unregister(id: Self.secureInputHintID)
        guard let shortcut else { return }
        center.register(
            id: Self.secureInputHintID, shortcut: shortcut, onKeyDown: { _ in onPress() }, onKeyUp: nil)
    }

    /// A refused combo must leave Carbon, which otherwise swallows the key in every other app.
    func applyAllowance() {
        syncCombos()
        syncModifierTaps()
    }

    /// Rebuilt wholesale, like the modifier-tap map, so an equivalent cannot outlive its binding.
    private func syncSecureInputEquivalents() {
        clearSecureInputEquivalents()
        combos.values.forEach { $0.reset() }
        guard isActive, let includesShift = secureInputEquivalentsIncludeShift else { return }
        let chord = KeyShortcut.hyperChord(includesShift: includesShift)
        let originals = Dictionary(uniqueKeysWithValues: combos.values.map { ($0.plan.shortcut, $0) })
        for combo in combos.values {
            guard let equivalent = combo.plan.shortcut.secureInputEquivalent(of: chord) else { continue }
            let original = originals[equivalent]
            if let original {
                center.unregister(id: original.id)
                secureInputReplacedIDs.append(original.id)
            }
            let id = "secureInputEquivalent." + combo.id
            center.register(
                id: id, shortcut: equivalent,
                onKeyDown: { [weak self] flags in
                    guard let self else { return }
                    let pressed =
                        secureInputPressed[id]
                        ?? (ModifierKey.rightControl.isHeld(in: flags) ? combo : original)
                    secureInputPressed[id] = pressed
                    pressed?.press()
                },
                onKeyUp: { [weak self] in
                    self?.secureInputPressed.removeValue(forKey: id)?.release()
                })
            secureInputEquivalentIDs.append(id)
        }
    }

    private func clearSecureInputEquivalents() {
        secureInputPressed.removeAll(keepingCapacity: true)
        secureInputEquivalentIDs.forEach { center.unregister(id: $0) }
        secureInputEquivalentIDs.removeAll(keepingCapacity: true)
        for id in secureInputReplacedIDs { if let combo = combos[id] { register(combo) } }
        secureInputReplacedIDs.removeAll(keepingCapacity: true)
    }

    /// Include Shift redefines the chord, and a stored combo has the old one baked in.
    func retargetHyperBindings(includesShift: Bool) {
        for action in candidateActions {
            guard let current = bindings[action] else { continue }
            let triggers = current.triggers.map { trigger in
                var trigger = trigger
                trigger.press = trigger.press.retargetingHyper(includesShift: includesShift)
                return trigger
            }
            guard let binding = HotKeyBinding(triggers), binding != current else { continue }
            // Skip a collision rather than clobber it: the second registration would fail silently.
            guard conflictOwner(of: binding, excluding: action) == nil else { continue }
            setBinding(binding, for: action)
        }
    }

    /// Also covers the action's own other triggers, which `conflictOwner(of:excluding:)` skips.
    func conflictOwner(
        of trigger: HotKeyTrigger, at index: Int, of action: HotKeyAction, includingExternal: Bool = false
    ) -> String? {
        let own = binding(for: action)?.triggers ?? []
        if own.enumerated().contains(where: { $0.offset != index && $0.element.conflicts(with: trigger) }) {
            return displayName(of: action)
        }
        return HotKeyBinding([trigger]).flatMap {
            conflictOwner(of: $0, excluding: action, includingExternal: includingExternal)
        }
    }

    func conflictOwner(
        of binding: HotKeyBinding, excluding action: HotKeyAction, includingExternal: Bool = false
    ) -> String? {
        for candidate in candidateActions where candidate != action {
            guard let other = self.binding(for: candidate) else { continue }
            if binding.conflicts(with: other) {
                return displayName(of: candidate)
            }
        }
        if includingExternal,
            binding.triggers.compactMap(\.press.shortcut).contains(where: center.isReservedOutsideApp)
        {
            return String(localized: "macOS or another app")
        }
        return nil
    }

    /// Every action that could hold a binding: the search space for conflicts and the map.
    private var candidateActions: [HotKeyAction] {
        if let candidateActionsCache { return candidateActionsCache }
        var actions = HotKeyAction.builtInActions
        actions += boundBundleIDs.map { .app(bundleID: $0) }
        actions += boundPaneBundleIDs.map { .settingsPane(bundleID: $0) }
        actions += boundCustomCommandIDs.map { .customCommand(id: $0) }
        actions += boundQuicklinkIDs.map { .quicklink(id: $0) }
        actions += boundWindowLayoutIDs.map { .windowLayout(id: $0) }
        actions += boundWindowRoomIDs.map { .windowRoom(id: $0) }
        actions += boundCustomWindowSizeIDs.map { .customWindowSize(id: $0) }
        actions += boundAppleShortcutIDs.map { .appleShortcut(id: $0) }
        actions += boundSnippetIDs.map { .snippet(id: $0) }
        actions += boundExtensionCommandEntryIDs.map { .extensionCommand(entryID: $0) }
        actions += SystemAction.ID.allCases.map { .systemAction(id: $0) }
        actions += WindowCommand.ID.allCases.map { .windowCommand(id: $0) }
        candidateActionsCache = actions
        return actions
    }

    func displayName(of action: HotKeyAction) -> String {
        switch action {
        case .togglePalette:
            return String(localized: "App Launcher")
        case .command(let id):
            return id.name
        case .app(let bundleID), .settingsPane(let bundleID):
            return displayName?(action) ?? bundleID
        case .customCommand:
            return displayName?(action) ?? String(localized: "Custom Command")
        case .systemAction(let id):
            return SystemActionCatalog.action(id: id).name
        case .windowCommand(let id):
            return WindowCommandCatalog.command(id: id)?.name ?? String(localized: "Window Command")
        case .windowLayout:
            return displayName?(action) ?? String(localized: "Window Layout")
        case .windowRoom:
            return displayName?(action) ?? String(localized: "Room")
        case .customWindowSize:
            return displayName?(action) ?? String(localized: "Custom Size")
        case .quicklink:
            return displayName?(action) ?? String(localized: "Quicklink")
        case .appleShortcut:
            return displayName?(action) ?? String(localized: "Apple Shortcut")
        case .snippet:
            return displayName?(action) ?? String(localized: "Snippet")
        case .extensionCommand:
            return displayName?(action) ?? String(localized: "Extension Command")
        }
    }

    /// Converges Carbon on the bindings, the allowed actions and the app in front.
    private func syncCombos() {
        guard isActive else { return }
        let wanted = comboPlans()
        guard wanted != combos.mapValues(\.plan) else { return }
        clearSecureInputEquivalents()
        for (id, combo) in combos where wanted[id] != combo.plan {
            center.unregister(id: id)
            combo.reset()
            combos[id] = nil
        }
        for (id, plan) in wanted where combos[id] == nil {
            let combo = ComboRegistration(id: id, plan: plan) { [weak self] in self?.perform($0) }
            combos[id] = combo
            register(combo)
        }
        if secureInputEquivalentsIncludeShift != nil { syncSecureInputEquivalents() }
    }

    /// One plan per chord, named after the first trigger that uses it, since Carbon takes it once.
    private func comboPlans() -> [String: ComboRegistration.Plan] {
        var plans: [String: ComboRegistration.Plan] = [:]
        var ids: [KeyShortcut: String] = [:]
        for action in candidateActions {
            guard let binding = bindings[action], allowsAction?(action) ?? true else { continue }
            for (index, trigger) in binding.triggers.enumerated() where trigger.applies(in: frontmostApp) {
                guard let shortcut = trigger.press.shortcut else { continue }
                let id = ids[shortcut] ?? action.defaultsKey + (index == 0 ? "" : "#\(index)")
                ids[shortcut] = id
                var plan = plans[id] ?? .init(shortcut: shortcut, actions: [:])
                // Stored duplicates keep running the first action, as when Carbon refused the second.
                if plan.actions[trigger.press.style] == nil { plan.actions[trigger.press.style] = action }
                plans[id] = plan
            }
        }
        return plans
    }

    private func register(_ combo: ComboRegistration) {
        center.register(
            id: combo.id, shortcut: combo.plan.shortcut, onKeyDown: { _ in combo.press() },
            onKeyUp: combo.needsRelease ? { combo.release() } : nil)
    }

    /// Rebuilt wholesale, so the map can't drift from what is on disk.
    private func syncModifierTaps() {
        guard isActive else { return }
        modifierTaps = [:]
        for action in candidateActions where allowsAction?(action) ?? true {
            for trigger in bindings[action]?.triggers ?? []
            where trigger.press.usesModifierTapMonitor && trigger.applies(in: frontmostApp)
                && modifierTaps[trigger.press] == nil
            {
                modifierTaps[trigger.press] = action
            }
        }
        modifierTapMonitor.update(bound: Set(modifierTaps.keys))
    }

    private func observeFrontmostApp() {
        let center = NSWorkspace.shared.notificationCenter
        frontmostApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        frontmostObserver = NotificationToken(
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier
                MainActor.assumeIsolated { self?.frontmostAppChanged(to: bundleID) }
            }, center: center)
    }

    /// Triggers limited to an app exist only while it is in front, so its keys work everywhere else.
    func frontmostAppChanged(to bundleID: String?) {
        guard bundleID != frontmostApp else { return }
        frontmostApp = bundleID
        guard bindings.values.contains(where: { $0.triggers.contains { !$0.apps.isEmpty } }) else { return }
        syncCombos()
        syncModifierTaps()
    }

    func perform(_ action: HotKeyAction) {
        // The category switch, the way each feature switch already guards its own funnel.
        guard allowsAction?(action) ?? true else { return }
        switch action {
        case .togglePalette: onTogglePalette?()
        case .command(let id): onRunCommand?(id)
        case .app(let bundleID): AppLauncher.toggle(bundleID: bundleID)
        case .settingsPane(let bundleID): AppLauncher.openSettingsPane(bundleID: bundleID)
        case .customCommand(let id): onRunCustomCommand?(id)
        case .systemAction(let id): onRunSystemAction?(id)
        case .windowCommand(let id): onRunWindowCommand?(id)
        case .windowLayout(let id): onRunWindowLayout?(id)
        case .windowRoom(let id): onEnterRoom?(id)
        case .customWindowSize(let id): onRunCustomWindowSize?(id)
        case .quicklink(let id): onOpenQuicklink?(id)
        case .appleShortcut(let id): onRunAppleShortcut?(id)
        case .snippet(let id): onExpandSnippet?(id)
        case .extensionCommand(let entryID): onRunExtensionCommand?(entryID)
        }
    }

    private func applyPause() {
        let paused = isRecording
        guard paused != center.isPaused else { return }
        if paused {
            secureInputPressed.removeAll(keepingCapacity: true)
            combos.values.forEach { $0.reset() }
        }
        center.isPaused = paused
        modifierTapMonitor.isPaused = paused
        if secureInputEquivalentsIncludeShift != nil { syncSecureInputEquivalents() }
    }

    // MARK: - UUID-keyed indexes

    private func boundIDs(key: String) -> [UUID] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }

    private func index(_ id: UUID, bound: Bool, key: String) {
        var set = Set(boundIDs(key: key))
        if bound { set.insert(id) } else { set.remove(id) }
        persist(set, key: key)
    }

    private func index(_ id: String, bound: Bool, key: String) {
        var set = Set(defaults.stringArray(forKey: key) ?? [])
        if bound { set.insert(id) } else { set.remove(id) }
        defaults.set(Array(set), forKey: key)
    }

    /// Drops bindings whose item is gone, deleted while Tinycast wasn't running.
    private func prune(key: String, live: Set<UUID>, action: (UUID) -> HotKeyAction) {
        let stored = Set(boundIDs(key: key))
        for id in stored.subtracting(live) {
            defaults.removeObject(forKey: action(id).defaultsKey)
        }
        persist(stored.intersection(live), key: key)
    }

    private func persist(_ ids: Set<UUID>, key: String) {
        defaults.set(ids.map { $0.uuidString.lowercased() }.sorted(), forKey: key)
    }
}
