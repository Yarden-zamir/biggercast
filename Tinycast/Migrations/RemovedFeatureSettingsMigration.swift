import Foundation

/// Fork: drops the settings.json sections of the features this fork removed.
enum RemovedFeatureSettingsMigration {
    private static let sections = ["ai", "quickActions", "dictation", "calendar"]

    static func run(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL), let cleaned = cleaned(data) else { return }
        // The file may be a link into a dotfiles repository, which has to stay a link.
        try? cleaned.write(to: fileURL.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Nil when there is nothing to drop, or when a rewrite would also drop a mistyped setting.
    static func cleaned(_ data: Data) -> Data? {
        guard let parsed = try? SettingsFileFormat.parse(data), !parsed.issues.isEmpty,
            parsed.issues.allSatisfy({ issue in sections.contains { issue == .unknownSetting($0) } })
        else { return nil }
        return SettingsFileFormat.render(parsed.values)
    }
}
