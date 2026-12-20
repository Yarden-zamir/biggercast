import Foundation
import Testing

/// A preferences domain of the test's own, kept in a temporary folder removed with it.
final class ScratchDefaults {
    let defaults: UserDefaults
    /// An absolute path, so cfprefsd stores the domain in `folder` and never in ~/Library/Preferences.
    let name: String
    private let folder: ScratchDirectory

    init(_ label: String = "defaults") throws {
        folder = try ScratchDirectory("defaults-\(label)")
        name = folder.url.appending(path: "preferences").path
        defaults = try #require(UserDefaults(suiteName: name))
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
    }
}
