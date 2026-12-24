import SwiftUI

@main
enum TinycastLaunch {
    static func main() {
        // A test host starts no app, so no suite ever runs under its hotkeys, monitors or prefs.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return NSApplication.shared.run()
        }
        LaunchedExecutable.pin()
        AppSettings.pinLanguage()
        switch ProcessRole.current {
        case .main: TinycastApp.main()
        case .settings: SettingsApp.main()
        }
    }
}

struct TinycastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    private let appName = Bundle.main.appDisplayName

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarInsertion) {
            MenuBarMenu(appName: appName)
        } label: {
            MenuBarLabel(appName: appName)
        }
        .commands { menuBarCommands }
    }

    /// Read in `body` for Observation; SwiftUI echoes the binding back, so only a change writes.
    private var menuBarInsertion: Binding<Bool> {
        let settings = AppCore.shared.settings
        let isInserted = settings.showInMenuBar
        return Binding(
            get: { isInserted },
            set: { inserted in
                guard inserted != settings.showInMenuBar else { return }
                settings.showInMenuBar = inserted
            })
    }

    /// Declared, not assigned to `NSApp.mainMenu`: SwiftUI rebuilds the menu on any scene change.
    @CommandsBuilder
    private var menuBarCommands: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(appName)") { AppCore.shared.settingsCoordinator.showAbout() }
            Button("Check for Updates…") { AppCore.shared.updateCoordinator.checkForUpdates() }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { AppCore.shared.launcherCoordinator.runCommand(.settings) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .appTermination) {}
    }
}
