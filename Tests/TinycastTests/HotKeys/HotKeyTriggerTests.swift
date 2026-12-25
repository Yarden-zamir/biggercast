import Carbon.HIToolbox
import Foundation
import SwiftUI
import Testing

@testable import Tinycast

@MainActor
struct HotKeyTriggerTests {
    nonisolated private static let key = KeyShortcut(carbonKeyCode: kVK_F5, carbonModifiers: 0)
    nonisolated private static let other = KeyShortcut(carbonKeyCode: kVK_ANSI_K, carbonModifiers: cmdKey)
    nonisolated private static let mail = "com.apple.mail"
    nonisolated private static let notes = "com.apple.Notes"

    nonisolated private static func press(
        _ key: KeyGesture.Key, _ taps: Int, holds: Bool = false
    ) -> HotKeyPress {
        HotKeyPress(KeyGesture(key: key, style: PressStyle(taps: taps, holds: holds)))
    }

    private static func binding(_ triggers: HotKeyTrigger...) throws -> HotKeyBinding {
        try #require(HotKeyBinding(triggers))
    }

    // MARK: Model

    @Test func aStyleHasOneSpelling() {
        #expect(Self.press(.combo(Self.key), 1) == .combo(Self.key))
        #expect(Self.press(.modifier(.leftCommand), 2) == .doubleModifier(.leftCommand))
        #expect(Self.press(.modifier(.globe), 1) == .globe)
        #expect(HotKeyPress.doubleTap(.command).styled(.double) == .doubleTap(.command))
        #expect(HotKeyPress.doubleTap(.command).styled(.single) == .modifier(.leftCommand))
    }

    @Test func aStyleStaysWithinItsRange() throws {
        #expect(PressStyle(taps: 0).taps == 1)
        #expect(PressStyle(taps: 99).taps == PressStyle.maxTaps)
        let stored = Data(#"{"taps":99,"holds":false}"#.utf8)
        #expect(try JSONDecoder().decode(PressStyle.self, from: stored).taps == PressStyle.maxTaps)
    }

    @Test func onePlainPressKeepsTheShapeEarlierBuildsWrote() throws {
        let stored = #"{"combo":{"_0":{"carbonKeyCode":96,"carbonModifiers":0}}}"#
        let binding = try JSONDecoder().decode(HotKeyBinding.self, from: Data(stored.utf8))
        #expect(binding == .combo(Self.key))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(data: try encoder.encode(binding), encoding: .utf8) == stored)
    }

    @Test func severalTriggersRoundTrip() throws {
        let binding = try Self.binding(
            HotKeyTrigger(press: .combo(Self.other)),
            HotKeyTrigger(press: Self.press(.combo(Self.key), 3, holds: true), apps: [Self.mail]))
        #expect(
            try JSONDecoder().decode(HotKeyBinding.self, from: JSONEncoder().encode(binding)) == binding)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(HotKeyBinding.self, from: Data("[]".utf8))
        }
    }

    @Test func onlyAppsThatHearBothTriggersMakeAConflict() {
        let everywhere = HotKeyTrigger(press: .combo(Self.key))
        let inMail = HotKeyTrigger(press: .combo(Self.key), apps: [Self.mail])
        let inNotes = HotKeyTrigger(press: .combo(Self.key), apps: [Self.notes])
        #expect(!inMail.conflicts(with: inNotes))
        #expect(everywhere.conflicts(with: inMail))
        #expect(inMail.conflicts(with: HotKeyTrigger(press: .combo(Self.key), apps: [Self.mail, Self.notes])))
        #expect(!everywhere.conflicts(with: HotKeyTrigger(press: Self.press(.combo(Self.key), 2))))
    }

    @Test func removingTheLastTriggerLeavesNoBinding() throws {
        let binding = HotKeyBinding.combo(Self.key)
        #expect(binding.replacing(at: 0, with: nil) == nil)
        let two = try #require(binding.replacing(at: 1, with: HotKeyTrigger(press: .combo(Self.other))))
        #expect(two.triggers.map(\.press) == [.combo(Self.key), .combo(Self.other)])
        #expect(two.replacing(at: 0, with: nil) == .combo(Self.other))
    }

    // MARK: Settings file

    @Test(arguments: [
        ("f5 x3", press(.combo(key), 3)), ("double-tap f5", press(.combo(key), 2)),
        ("hold f5", press(.combo(key), 1, holds: true)),
        ("hold double-tap f5", press(.combo(key), 2, holds: true)),
        ("hold left cmd", press(.modifier(.leftCommand), 1, holds: true)),
        ("right option x4", press(.modifier(.rightOption), 4)), ("globe x3", press(.modifier(.globe), 3))
    ])
    func aStyleIsSpelledAndReadBack(_ text: String, _ press: HotKeyPress) {
        let spelling = HotKeySpelling(characters: [:], hyperModifiers: nil)
        #expect(spelling.text(for: HotKeyBinding(press)) == text)
        #expect(spelling.binding(from: text) == HotKeyBinding(press))
    }

    @Test func severalTriggersAndTheirAppsAreSpelledInOneLine() throws {
        let spelling = HotKeySpelling(characters: [kVK_ANSI_K: "k"], hyperModifiers: nil)
        let binding = try Self.binding(
            HotKeyTrigger(press: .combo(Self.other)),
            HotKeyTrigger(press: .modifier(.leftCommand), apps: [Self.notes, Self.mail]))
        let text = "cmd+k or left cmd in com.apple.Notes, com.apple.mail"
        #expect(spelling.text(for: binding) == text)
        #expect(spelling.binding(from: text) == binding)
        #expect(HotKeySpelling.usesModifierOnlyPress(in: text))
        #expect(!HotKeySpelling.usesModifierOnlyPress(in: "cmd+k or f5 x2"))
    }

    @Test(arguments: [
        "f5 x0", "f5 x1", "f5 x10", "f5 or", "f5 or nope", "f5 in ", "hold", "hold double-tap f5 x3"
    ])
    func aMalformedTriggerRefusesTheWholeLine(_ text: String) {
        #expect(HotKeySpelling(characters: [:], hyperModifiers: nil).binding(from: text) == nil)
    }

    // MARK: Dispatch

    @MainActor
    private struct Rig {
        let scratch: ScratchDefaults
        let manager: HotKeyManager
        let center: FakeHotKeyCenter

        init() throws {
            scratch = try ScratchDefaults("hotkey-triggers")
            (manager, center) = HotKeyDispatchTests.manager(on: scratch.defaults)
            manager.activate()
            manager.frontmostAppChanged(to: "test.front")
        }

        var shortcuts: [KeyShortcut] { center.entries.values.map(\.shortcut) }
    }

    @Test func everyTriggerOfAnActionRunsIt() throws {
        let rig = try Rig()
        var toggles = 0
        rig.manager.onTogglePalette = { toggles += 1 }
        rig.manager.setTrigger(HotKeyTrigger(press: .combo(Self.key)), at: 0, for: .togglePalette)
        rig.manager.setTrigger(HotKeyTrigger(press: .combo(Self.other)), at: 1, for: .togglePalette)
        #expect(Set(rig.shortcuts) == [Self.key, Self.other])
        for entry in rig.center.entries.values { entry.tap() }
        #expect(toggles == 2)

        rig.manager.setTrigger(nil, at: 0, for: .togglePalette)
        #expect(rig.shortcuts == [Self.other])
    }

    @Test func oneKeyRunsDifferentActionsByStyle() throws {
        let rig = try Rig()
        var toggles = 0
        var commands: [CommandID] = []
        rig.manager.onTogglePalette = { toggles += 1 }
        rig.manager.onRunCommand = { commands.append($0) }
        rig.manager.setBinding(HotKeyBinding(Self.press(.combo(Self.key), 2)), for: .togglePalette)
        rig.manager.setBinding(HotKeyBinding(Self.press(.combo(Self.key), 3)), for: .command(.searchEmoji))
        #expect(rig.center.entries.count == 1, "Carbon takes a chord once")

        let entry = try #require(rig.center.entries.values.first)
        for _ in 0..<3 { entry.tap() }
        #expect(commands == [.searchEmoji])
        #expect(toggles == 0)
    }

    @Test func aTriggerLimitedToAnAppLeavesTheKeyAloneElsewhere() throws {
        let rig = try Rig()
        rig.manager.setBinding(
            HotKeyBinding([HotKeyTrigger(press: .combo(Self.key), apps: [Self.mail])]), for: .togglePalette)
        #expect(rig.center.entries.isEmpty)
        rig.manager.frontmostAppChanged(to: Self.mail)
        #expect(rig.shortcuts == [Self.key])
        rig.manager.frontmostAppChanged(to: Self.notes)
        #expect(rig.center.entries.isEmpty)
    }

    @Test func theShortcutsPanelFitsItsWidth() throws {
        let rig = try Rig()
        rig.manager.setBinding(
            try Self.binding(
                HotKeyTrigger(press: .combo(Self.other)),
                HotKeyTrigger(press: Self.press(.modifier(.leftCommand), 3, holds: true)),
                HotKeyTrigger(press: Self.press(.combo(Self.key), 2), apps: [Self.mail, Self.notes])),
            for: .togglePalette)
        let folder = try ScratchDirectory("shortcuts-panel")
        let ranking = LauncherRankingStore(fileURL: folder.url.appending(path: "ranking.json"))
        let index = AppIndex(ranking: ranking, aliases: AliasStore(defaults: rig.scratch.defaults))
        let panel = VStack(spacing: Theme.Spacing.xl) {
            ShortcutRecorder(action: .togglePalette)
            ShortcutTriggersPanel(action: .togglePalette)
        }
        .padding()
        .environment(rig.manager)
        .environment(index)
        .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: panel)
        host.frame.size = host.fittingSize
        let window = NSWindow(
            contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width <= Theme.Size.editorSheetWidth + 40)
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        Attachment.record(
            try #require(image.representation(using: .png, properties: [:])), named: "Shortcuts panel.png")
    }

    @Test func aHoldInProgressEndsWhenARecorderOpens() async throws {
        let rig = try Rig()
        var toggles = 0
        rig.manager.onTogglePalette = { toggles += 1 }
        rig.manager.setBinding(
            HotKeyBinding(Self.press(.combo(Self.key), 1, holds: true)), for: .togglePalette)
        try #require(rig.center.entries.values.first).press()
        rig.manager.isRecordingInSettings = true
        try await Task.sleep(for: .seconds(PressCounter.holdDelay * 2))
        #expect(toggles == 0)
    }

    @Test func storedDuplicatesKeepRunningTheFirstAction() throws {
        let scratch = try ScratchDefaults("hotkey-duplicates")
        let stored = String(decoding: try JSONEncoder().encode(HotKeyBinding.combo(Self.key)), as: UTF8.self)
        for action in [HotKeyAction.togglePalette, .command(.searchEmoji)] {
            scratch.defaults.set(stored, forKey: action.defaultsKey)
        }
        let (manager, center) = HotKeyDispatchTests.manager(on: scratch.defaults)
        HotKeyDispatchTests.loadWithNoAuthoredItems(manager)
        manager.activate()
        var toggles = 0
        var commands = 0
        manager.onTogglePalette = { toggles += 1 }
        manager.onRunCommand = { _ in commands += 1 }
        for entry in center.entries.values { entry.tap() }
        #expect(toggles == 1)
        #expect(commands == 0)
    }

    @Test(arguments: [HotKeyPress.combo(key), .modifier(.rightOption)])
    func aSwitchedOffDuplicateDoesNotBlockTheOther(_ press: HotKeyPress) throws {
        let scratch = try ScratchDefaults("hotkey-off-duplicate")
        let stored = String(decoding: try JSONEncoder().encode(HotKeyBinding(press)), as: UTF8.self)
        for action in [HotKeyAction.togglePalette, .command(.searchEmoji)] {
            scratch.defaults.set(stored, forKey: action.defaultsKey)
        }
        let monitor = ModifierTapMonitor(
            installer: .init(create: { _, _, _ in nil }, enable: { _, _ in }, currentFlags: { 0 }))
        let center = FakeHotKeyCenter()
        let manager = HotKeyManager(
            defaults: scratch.defaults, center: center, modifierTapMonitor: monitor)
        HotKeyDispatchTests.loadWithNoAuthoredItems(manager)
        manager.allowsAction = { $0 != .togglePalette }
        var commands = 0
        manager.onRunCommand = { _ in commands += 1 }
        manager.activate()
        for entry in center.entries.values { entry.tap() }
        if press.usesModifierTapMonitor { monitor.onTrigger?(press) }
        #expect(commands == 1)
    }

    @Test func aDoublePressOfEitherSideHidesEveryLongerCount() {
        let triple = Self.press(.modifier(.leftCommand), 3)
        #expect(HotKeyPress.doubleTap(.command).conflicts(with: triple))
        #expect(triple.conflicts(with: .doubleTap(.command)))
        #expect(!HotKeyPress.doubleModifier(.leftCommand).conflicts(with: triple))
        #expect(!HotKeyPress.doubleTap(.option).conflicts(with: triple))
    }

    @Test func anActionCannotTakeItsOwnShortcutTwice() throws {
        let rig = try Rig()
        rig.manager.setBinding(.combo(Self.key), for: .togglePalette)
        let trigger = HotKeyTrigger(press: .combo(Self.key))
        #expect(rig.manager.conflictOwner(of: trigger, at: 1, of: .togglePalette) != nil)
        #expect(rig.manager.conflictOwner(of: trigger, at: 0, of: .togglePalette) == nil)
    }
}
