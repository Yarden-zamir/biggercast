import Testing

@testable import Tinycast

struct PaletteTabTests {
    @Test func theLauncherAndTheClipboardHandTheQueryToEachOther() {
        #expect(
            PaletteTabAction.resolve(mode: .launcher, clipboardEnabled: true) == .carryQuery(.clipboard))
        #expect(
            PaletteTabAction.resolve(mode: .clipboard, clipboardEnabled: true) == .carryQuery(.launcher))
    }

    @Test func aClipboardThatIsOffIsSkipped() {
        #expect(
            PaletteTabAction.resolve(mode: .launcher, clipboardEnabled: false) == .carryQuery(.launcher))
    }

    /// A sub-screen is reached by a command or a hotkey, so Tab leaves rather than ringing on.
    @Test(arguments: [
        PaletteMode.emoji, .fileSearch, .calculatorHistory, .quicklinks, .snippets, .customCommands,
        .extensionCommand
    ])
    func aSubScreenExitsToTheLauncher(_ mode: PaletteMode) {
        #expect(PaletteTabAction.resolve(mode: mode, clipboardEnabled: true) == .carryQuery(.launcher))
    }
}
