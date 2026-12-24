import Foundation
import Testing

@testable import Tinycast

struct RemovedFeatureSettingsMigrationTests {
    static let old = Data(
        """
        {
          "general": { "showInMenuBar": false },
          "ai": { "enabled": false, "commands": {} },
          "quickActions": { "commands": {} },
          "dictation": { "shortcut": "cmd+k" },
          "calendar": { "span": "today" },
          "extensions": { "showInLauncher": true }
        }
        """.utf8)

    @Test func theRemovedSectionsGoAndEverythingElseStays() throws {
        let cleaned = try #require(RemovedFeatureSettingsMigration.cleaned(Self.old))
        let parsed = try SettingsFileFormat.parse(cleaned)
        #expect(parsed.issues.isEmpty)
        #expect(parsed.values == [.showInMenuBar: .bool(false), .extensionsShowInLauncher: .bool(true)])
        #expect(RemovedFeatureSettingsMigration.cleaned(cleaned) == nil, "a second run changes nothing")
    }

    @Test(arguments: [
        #"{ "ai": {}, "clipboard": { "enabeld": true } }"#, #"{ "ai": {}, "clipbord": {} }"#, "{ not json"
    ])
    func aFileWithAnotherProblemIsLeftForTheReport(_ text: String) {
        #expect(RemovedFeatureSettingsMigration.cleaned(Data(text.utf8)) == nil)
    }

    @Test func aLinkedFileStaysALink() throws {
        let scratch = try ScratchDirectory("removed-settings")
        let target = scratch.url.appending(path: "dotfiles.json")
        let link = scratch.url.appending(path: "settings.json")
        try Self.old.write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        RemovedFeatureSettingsMigration.run(fileURL: link)

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try SettingsFileFormat.parse(Data(contentsOf: target)).issues.isEmpty)
    }
}
