import Foundation
import Testing

@testable import Tinycast

/// What keeps an upstream merge from turning the fork back into upstream. See docs/fork.md.
struct ForkTests {
    @Test func theUpdateFeedReadsTheForkNotUpstream() {
        #expect(ReleaseFeed.repository == "Yarden-zamir/biggercast")
    }

    @MainActor
    @Test(arguments: [
        ("https://github.com/abue-ammar/tinycast/releases/download/v99.0.0/Tinycast-99.0.0.zip", false),
        ("https://github.com/Yarden-zamir/biggercast/releases/download/v99.0.0/Tinycast-99.0.0.zip", true)
    ])
    func onlyAForkReleaseCachedOnDiskIsOffered(_ assetURL: String, _ offered: Bool) throws {
        let directory = try ScratchDirectory("fork-update-cache")
        let file = directory.url.appending(path: "update-check.json")
        let cache =
            #"{"lastCheckedAt":0,"latest":{"version":"99.0.0","tag":"v99.0.0","assetURL":"\#(assetURL)","assetSize":1}}"#
        try Data(cache.utf8).write(to: file)
        let store = UpdateCheckStore(
            channel: .stable, runningVersion: AppVersion("0.19.1"), fileURL: file, fetch: { nil })
        #expect((store.update != nil) == offered)
    }

    @Test func aForkReleaseIsNeverOfferedByTheInAppUpdater() throws {
        let release: [String: Any] = [
            "tag_name": "fork-v0.19.1-42-abc1234", "prerelease": false, "draft": false,
            "assets": [
                [
                    "name": "Tinycast-fork-v0.19.1-42-abc1234.zip", "size": 1,
                    "browser_download_url": "https://example.com/a.zip"
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: [release])
        #expect(ReleaseFeed.newest(from: data, channel: .stable) == nil)
    }
}
