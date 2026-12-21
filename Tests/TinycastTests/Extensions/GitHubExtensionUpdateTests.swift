import Foundation
import Synchronization
import Testing

@testable import Tinycast

@MainActor
struct GitHubExtensionUpdateTests {
    nonisolated static let root = ExtensionGitHubSource("acme/widgets")!
    nonisolated static let folder = ExtensionGitHubSource(
        "https://github.com/acme/widgets/tree/release/extensions/clock")!

    // MARK: Source parameters

    @Test func theSourceParametersSurviveARelaunch() throws {
        let directory = try ScratchDirectory("github-installs")
        let file = directory.url.appending(path: "extension-github-installs.json")
        ExtensionGitHubInstallStore(fileURL: file).record(Self.folder, commitSHA: "aaa", for: "clock")

        let reopened = ExtensionGitHubInstallStore(fileURL: file)
        let entry = try #require(reopened.entries["clock"])
        #expect(entry.source == Self.folder)
        #expect(entry.source.owner == "acme" && entry.source.repository == "widgets")
        #expect(entry.source.ref == "release" && entry.source.path == "extensions/clock")
        #expect(entry.installedSHA == "aaa")

        reopened.forget("clock")
        #expect(ExtensionGitHubInstallStore(fileURL: file).entries.isEmpty)
    }

    @Test func gitHubTrackingStaysOutOfTheStoreVersionsThatICloudSyncReads() throws {
        let directory = try ScratchDirectory("github-installs")
        let storeFile = directory.url.appending(path: "extension-versions.json")
        let gitHubFile = directory.url.appending(path: "extension-github-installs.json")
        ExtensionGitHubInstallStore(fileURL: gitHubFile).record(Self.root, commitSHA: "aaa", for: "widgets")
        #expect(ExtensionVersionStore(fileURL: storeFile).tracked.isEmpty)
        #expect(ExtensionCatalog.gitHubInstallsFile() != ExtensionCatalog.storeVersionsFile())
    }

    // MARK: The commit asked about

    @Test func aRootInstallAsksForTheDefaultBranchsNewestCommit() throws {
        let url = try #require(Self.root.latestCommitURL)
        #expect(url.absoluteString == "https://api.github.com/repos/acme/widgets/commits?per_page=1")
    }

    @Test func aFolderInstallAsksOnlyAboutCommitsThatTouchItsFolderOnItsRef() throws {
        let url = try #require(Self.folder.latestCommitURL)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.contains(URLQueryItem(name: "sha", value: "release")))
        #expect(items.contains(URLQueryItem(name: "path", value: "extensions/clock")))
        #expect(items.contains(URLQueryItem(name: "per_page", value: "1")))
    }

    @Test func aPinnedSourceDownloadsTheRecordedCommit() throws {
        let pinned = Self.folder.pinned(to: "0123abc")
        #expect(pinned.owner == "acme" && pinned.path == "extensions/clock" && pinned.ref == "0123abc")
        #expect(
            pinned.rawURL(for: "package.json")?.absoluteString
                == "https://raw.githubusercontent.com/acme/widgets/0123abc/extensions/clock/package.json")
    }

    // MARK: What GitHub said

    @Test(
        arguments: [
            (
                200, #"[{"sha":"bbb"}]"#, nil,
                ExtensionGitHubSource.CommitCheck.latest(sha: "bbb", etag: "\"e1\"")
            ),
            (200, "[]", nil, .failed),
            (200, "not json", nil, .failed),
            (304, "", nil, .unchanged),
            (403, #"{"message":"API rate limit exceeded"}"#, "0", .rateLimited),
            (403, #"{"message":"Forbidden"}"#, "12", .failed),
            (429, "", nil, .rateLimited),
            (404, "", nil, .failed),
            (500, "", nil, .failed)
        ] as [(Int, String, String?, ExtensionGitHubSource.CommitCheck)])
    func eachAnswerReadsAsWhatItMeans(
        _ status: Int, _ body: String, _ remaining: String?, _ expected: ExtensionGitHubSource.CommitCheck
    ) {
        let check = ExtensionGitHubSource.interpretCommits(
            status: status, etag: "\"e1\"", rateLimitRemaining: remaining, body: Data(body.utf8))
        #expect(check == expected)
    }

    @Test func aNewerCommitIsAnUpdateAndAnOlderAnswerNeverInventsOne() {
        var entry = ExtensionGitHubInstallStore.Entry(
            source: Self.folder, installedSHA: "aaa", latestSHA: "aaa", etag: "\"e0\"")
        for quiet in [ExtensionGitHubSource.CommitCheck.unchanged, .rateLimited, .failed] {
            entry.apply(quiet)
            #expect(!entry.isBehind)
            #expect(entry.etag == "\"e0\"")
        }
        entry.apply(.latest(sha: "bbb", etag: "\"e1\""))
        #expect(entry.isBehind)
        #expect(entry.etag == "\"e1\"")
        // A 304 keeps the answer it last had, so the update stays offered.
        entry.apply(.unchanged)
        #expect(entry.isBehind)
    }

    @Test func anInstallThatCouldNotLearnItsCommitAdoptsTheFirstAnswer() {
        var entry = ExtensionGitHubInstallStore.Entry(source: Self.root, installedSHA: nil, latestSHA: nil)
        entry.apply(.latest(sha: "ccc", etag: nil))
        #expect(entry.installedSHA == "ccc")
        #expect(!entry.isBehind)
    }

    // MARK: The request

    @Test func aCheckSendsItsETagAndReadsA304AsNoChange() async throws {
        let fixture = GitHubFixture(.init(status: 304, headers: [:], body: Data()))
        let check = await fixture.client.latestCommit(of: Self.folder, etag: "\"e1\"")
        #expect(check == .unchanged)
        let request = try #require(fixture.lastRequest)
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"e1\"")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Tinycast")
        #expect(request.url?.query()?.contains("path=extensions/clock") == true)
    }

    @Test func aCheckReadsTheNewestCommitAndItsETag() async {
        let fixture = GitHubFixture(
            .init(status: 200, headers: ["ETag": "\"e2\""], body: Data(#"[{"sha":"ddd"}]"#.utf8)))
        let check = await fixture.client.latestCommit(of: Self.root, etag: nil)
        #expect(check == .latest(sha: "ddd", etag: "\"e2\""))
        #expect(fixture.lastRequest?.value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func anExhaustedBudgetIsRateLimitedNotAnError() async {
        let fixture = GitHubFixture(
            .init(
                status: 403, headers: ["X-RateLimit-Remaining": "0"],
                body: Data(#"{"message":"API rate limit exceeded"}"#.utf8)))
        let check = await fixture.client.latestCommit(of: Self.root, etag: nil)
        #expect(check == .rateLimited)
    }

    @Test func aNetworkFailureIsQuiet() async {
        let fixture = GitHubFixture(nil)
        let check = await fixture.client.latestCommit(of: Self.root, etag: nil)
        #expect(check == .failed)
    }

    // MARK: The daily check

    @Test func theDailyCheckWaitsADayAndNeverRunsInTheLoginRush() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let day = ExtensionGitHubUpdateSchedule.interval
        let delay = ExtensionGitHubUpdateSchedule.startupDelay
        #expect(
            ExtensionGitHubUpdateSchedule.nextCheck(after: nil, now: now) == now.addingTimeInterval(delay))
        #expect(
            ExtensionGitHubUpdateSchedule.nextCheck(after: now.addingTimeInterval(-3 * day), now: now)
                == now.addingTimeInterval(delay))
        #expect(
            ExtensionGitHubUpdateSchedule.nextCheck(after: now.addingTimeInterval(-3600), now: now)
                == now.addingTimeInterval(day - 3600))
    }

    @Test func theDailyCheckRunsOnlyWhileItsSwitchIsOnAndAnnouncesWhatItFinds() async throws {
        let rig = try ScheduleRig()
        rig.schedule.apply()
        #expect(!rig.schedule.isRunning)

        rig.settings.extensionsEnabled = true
        rig.settings.extensionsCheckGitHubUpdates = true
        rig.schedule.apply()
        #expect(rig.schedule.isRunning)
        try await rig.waitFor { rig.announced == [["clock"]] }
        #expect(rig.checks >= 1)
        #expect(rig.recorded != nil)

        rig.settings.extensionsCheckGitHubUpdates = false
        rig.schedule.apply()
        #expect(!rig.schedule.isRunning)
        let checks = rig.checks
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.checks == checks)
    }

    @Test func turningExtensionsOffStopsTheDailyCheck() throws {
        let rig = try ScheduleRig()
        rig.settings.extensionsCheckGitHubUpdates = true
        rig.schedule.apply()
        #expect(!rig.schedule.isRunning)
    }

    // MARK: Updating keeps what the user set

    @Test func reinstallingReplacesOnlyTheFolderAndKeepsPreferencesAndStorage() throws {
        let scratch = try ScratchDirectory("github-update")
        let extensions = scratch.url.appending(path: "extensions")
        let storage = ExtensionStorage(directory: scratch.url.appending(path: "extension-data"))
        storage.setPreference(extension: "clock", key: "city", value: .string("Tel Aviv"))

        let first = try Self.build(in: scratch.url.appending(path: "v1"), body: "1")
        try ExtensionCatalog.install(from: first, in: extensions)
        let second = try Self.build(in: scratch.url.appending(path: "v2"), body: "2")
        let installed = try ExtensionCatalog.install(from: second, in: extensions)

        let command = try String(contentsOf: installed.directory.appending(path: "main.js"), encoding: .utf8)
        #expect(command == "2")
        #expect(storage.preference(extension: "clock", key: "city") == .string("Tel Aviv"))
        // A shortcut is keyed by the launcher entry id, which an update leaves as it was.
        #expect(installed.manifest.name == "clock")
    }

    nonisolated static func build(in directory: URL, body: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest =
            #"{"name":"clock","title":"Clock","commands":[{"name":"main","title":"Main","mode":"view"}]}"#
        try Data(manifest.utf8).write(to: directory.appending(path: "package.json"))
        try Data(body.utf8).write(to: directory.appending(path: "main.js"))
        return directory
    }
}

@MainActor
private final class ScheduleRig {
    let scratch: ScratchDefaults
    let settings: AppSettings
    private(set) var checks = 0
    private(set) var recorded: Date?
    private(set) var announced: [Set<String>] = []
    private(set) var schedule: ExtensionGitHubUpdateSchedule!

    init() throws {
        scratch = try ScratchDefaults("github-schedule")
        settings = AppSettings(defaults: scratch.defaults, domain: scratch.name)
        // The first check is due at once; after it, a wait that never ends holds the loop still.
        schedule = ExtensionGitHubUpdateSchedule(
            settings: settings,
            hooks: .init(
                check: { [weak self] in
                    self?.checks += 1
                    return self?.checks == 1 ? ["clock"] : []
                },
                lastCheck: { [weak self] in self?.recorded },
                recordCheck: { [weak self] in self?.recorded = $0 },
                announce: { [weak self] in self?.announced.append($0) }),
            wait: { [weak self] _ in
                if self?.checks ?? 0 > 0 { try await Task.sleep(for: .seconds(3600)) }
            })
    }

    func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

/// Answers GitHub requests from memory, so a suite never reaches the network.
private struct GitHubFixture {
    struct Answer: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    /// One slot per fixture, found by the header its session adds, so parallel tests never collide.
    struct Slot: Sendable {
        var answer: Answer?
        var lastRequest: URLRequest?
    }

    static let slots = Mutex<[String: Slot]>([:])
    static let header = "X-Tinycast-Fixture"

    let id: String
    let client: ExtensionStoreClient

    init(_ answer: Answer?) {
        let id = UUID().uuidString
        self.id = id
        Self.slots.withLock { $0[id] = Slot(answer: answer) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GitHubProtocol.self]
        configuration.httpAdditionalHeaders = [Self.header: id]
        client = ExtensionStoreClient(session: URLSession(configuration: configuration))
    }

    var lastRequest: URLRequest? { Self.slots.withLock { $0[id]?.lastRequest } }
}

private final class GitHubProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: GitHubFixture.header) ?? ""
        let answer = GitHubFixture.slots.withLock { slots -> GitHubFixture.Answer? in
            slots[id]?.lastRequest = request
            return slots[id]?.answer
        }
        guard let answer, let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
