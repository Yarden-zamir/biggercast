import Foundation
import Synchronization
import Testing

@testable import Tinycast

@MainActor
struct GitHubExtensionUpdateTests {
    nonisolated static let root = ExtensionGitHubSource("acme/widgets")!
    nonisolated static let folder = ExtensionGitHubSource(
        "https://github.com/acme/widgets/tree/release/extensions/clock")!

    private static func store(in directory: ScratchDirectory) -> ExtensionGitHubInstallStore {
        ExtensionGitHubInstallStore(fileURL: directory.url.appending(path: "extension-github-installs.json"))
    }

    // MARK: Source parameters

    @Test func theSourceParametersSurviveARelaunch() throws {
        let directory = try ScratchDirectory("github-installs")
        Self.store(in: directory).record(Self.folder, commitSHA: "aaa", etag: "\"e0\"", for: "clock")

        let reopened = Self.store(in: directory)
        let entry = try #require(reopened.entries["clock"])
        #expect(entry.source == Self.folder)
        #expect(entry.source.owner == "acme" && entry.source.repository == "widgets")
        #expect(entry.source.ref == "release" && entry.source.path == "extensions/clock")
        #expect(entry.installedSHA == "aaa" && entry.etag == "\"e0\"")

        reopened.forget("clock")
        #expect(Self.store(in: directory).entries.isEmpty)
    }

    @Test func gitHubTrackingStaysOutOfTheStoreVersionsThatICloudSyncReads() throws {
        let directory = try ScratchDirectory("github-installs")
        Self.store(in: directory).record(Self.root, commitSHA: "aaa", etag: nil, for: "widgets")
        let versions = ExtensionVersionStore(
            fileURL: directory.url.appending(path: "extension-versions.json"))
        #expect(versions.tracked.isEmpty)
        #expect(ExtensionCatalog.gitHubInstallsFile() != ExtensionCatalog.storeVersionsFile())
    }

    @Test func reinstallingStartsFreshSoNoOldETagOrAnnouncementLingers() throws {
        let directory = try ScratchDirectory("github-installs")
        let store = Self.store(in: directory)
        store.record(Self.folder, commitSHA: "aaa", etag: "\"old\"", for: "clock")
        let asked = try #require(store.entries["clock"])
        store.apply(.latest(sha: "bbb", etag: "\"new\""), for: "clock", askedAbout: asked)
        _ = store.takeUnannounced(among: ["clock"])

        store.record(Self.folder, commitSHA: "bbb", etag: "\"install\"", for: "clock")
        let entry = try #require(store.entries["clock"])
        #expect(
            entry == .init(source: Self.folder, installedSHA: "bbb", latestSHA: "bbb", etag: "\"install\""))
        #expect(entry.announcedSHA == nil)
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

    /// The installer asks for the folder's newest commit first, then fetches that commit's tree.
    @Test func anInstallIsPinnedToTheCommitItAskedForAndNamesTheUsersRefOnFailure() async throws {
        let fixture = GitHubFixture { request in
            if request.url?.absoluteString.contains("/commits?") == true {
                return .init(
                    status: 200, headers: ["ETag": "\"e9\""], body: Data(#"[{"sha":"c0ffee"}]"#.utf8))
            }
            // The root tree has no `extensions` folder, so the walk to the path stops here.
            return .init(status: 200, headers: [:], body: Data(#"{"tree":[]}"#.utf8))
        }
        let installer = ExtensionInstaller(client: fixture.client)
        var message = ""
        do {
            _ = try await installer.install(Self.folder, onProgress: { _ in })
        } catch {
            message = error.localizedDescription
        }
        let urls = fixture.requests.compactMap(\.url?.absoluteString)
        #expect(urls.first?.contains("/commits?") == true)
        #expect(urls.dropFirst().first?.hasSuffix("/git/trees/c0ffee") == true)
        #expect(message.contains("at release"))
        #expect(!message.contains("c0ffee"))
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

    @Test func aNewerCommitIsAnUpdateAndAQuietAnswerNeverInventsOne() {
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

    @Test func anAnswerAboutAReplacedInstallIsDropped() throws {
        let directory = try ScratchDirectory("github-installs")
        let store = Self.store(in: directory)
        let main = try #require(ExtensionGitHubSource("acme/widgets/tree/main/extensions/clock"))
        store.record(main, commitSHA: "aaa", etag: nil, for: "clock")
        let asked = try #require(store.entries["clock"])
        store.record(Self.folder, commitSHA: "rrr", etag: nil, for: "clock")
        store.apply(.latest(sha: "mmm", etag: "\"main\""), for: "clock", askedAbout: asked)
        let entry = try #require(store.entries["clock"])
        #expect(entry.source == Self.folder && entry.latestSHA == "rrr" && !entry.isBehind)
    }

    @Test func eachNewerCommitIsAnnouncedOnceEvenAcrossARelaunch() throws {
        let directory = try ScratchDirectory("github-installs")
        let store = Self.store(in: directory)
        store.record(Self.folder, commitSHA: "aaa", etag: nil, for: "clock")
        var asked = try #require(store.entries["clock"])
        store.apply(.latest(sha: "bbb", etag: nil), for: "clock", askedAbout: asked)
        #expect(store.takeUnannounced(among: ["clock"]) == ["clock"])
        #expect(store.takeUnannounced(among: ["clock"]).isEmpty)

        let relaunched = Self.store(in: directory)
        asked = try #require(relaunched.entries["clock"])
        relaunched.apply(.unchanged, for: "clock", askedAbout: asked)
        #expect(relaunched.takeUnannounced(among: ["clock"]).isEmpty)

        relaunched.apply(.latest(sha: "ccc", etag: nil), for: "clock", askedAbout: asked)
        #expect(relaunched.takeUnannounced(among: ["clock"]) == ["clock"])
        #expect(relaunched.takeUnannounced(among: []).isEmpty)
    }

    // MARK: The request

    @Test func aCheckSendsItsETagAndReadsA304AsNoChange() async throws {
        let fixture = GitHubFixture { _ in .init(status: 304, headers: [:], body: Data()) }
        let check = await fixture.client.latestCommit(of: Self.folder, etag: "\"e1\"")
        #expect(check == .unchanged)
        let request = try #require(fixture.requests.last)
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"e1\"")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Tinycast")
        #expect(request.url?.query()?.contains("path=extensions/clock") == true)
    }

    @Test func aCheckReadsTheNewestCommitAndItsETag() async {
        let fixture = GitHubFixture { _ in
            .init(status: 200, headers: ["ETag": "\"e2\""], body: Data(#"[{"sha":"ddd"}]"#.utf8))
        }
        let check = await fixture.client.latestCommit(of: Self.root, etag: nil)
        #expect(check == .latest(sha: "ddd", etag: "\"e2\""))
        #expect(fixture.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func anExhaustedBudgetIsRateLimitedNotAnError() async {
        let fixture = GitHubFixture { _ in
            .init(
                status: 403, headers: ["X-RateLimit-Remaining": "0"],
                body: Data(#"{"message":"API rate limit exceeded"}"#.utf8))
        }
        #expect(await fixture.client.latestCommit(of: Self.root, etag: nil) == .rateLimited)
    }

    @Test func aNetworkFailureIsQuiet() async {
        let fixture = GitHubFixture { _ in nil }
        #expect(await fixture.client.latestCommit(of: Self.root, etag: nil) == .failed)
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

    @Test func theSwitchStartsTheCheckWhichWaitsOutTheStartupDelayAndAnnounces() async throws {
        let rig = try ScheduleRig(outcomes: [.init(answered: true, unannounced: ["clock"])])
        rig.schedule.start()
        #expect(!rig.schedule.isRunning)

        rig.settings.extensionsEnabled = true
        rig.settings.extensionsCheckGitHubUpdates = true
        try await rig.waitFor { rig.announced == [["clock"]] }
        #expect(rig.schedule.isRunning)
        #expect(rig.waits.first == ExtensionGitHubUpdateSchedule.startupDelay)

        rig.settings.extensionsCheckGitHubUpdates = false
        try await rig.waitFor { !rig.schedule.isRunning }
        rig.schedule.stop()
    }

    @Test func aCheckNobodyAnsweredRetriesInAnHourAndAnnouncesNothing() async throws {
        let rig = try ScheduleRig(outcomes: [.init(answered: false)])
        rig.settings.extensionsEnabled = true
        rig.settings.extensionsCheckGitHubUpdates = true
        rig.schedule.apply()
        try await rig.waitFor { rig.waits.count == 2 }
        #expect(rig.waits.dropFirst().first == ExtensionGitHubUpdateSchedule.retryInterval)
        #expect(rig.announced.isEmpty)
        rig.schedule.stop()
    }

    @Test func turningExtensionsOffStopsACheckInProgress() async throws {
        let rig = try ScheduleRig(outcomes: [])
        rig.settings.extensionsEnabled = true
        rig.settings.extensionsCheckGitHubUpdates = true
        rig.schedule.start()
        #expect(rig.schedule.isRunning)
        rig.settings.extensionsEnabled = false
        try await rig.waitFor { !rig.schedule.isRunning }
        rig.schedule.stop()
    }

    @Test func anAnsweredCheckWaitsADayRatherThanAMinute() async throws {
        let rig = try ScheduleRig(outcomes: [.init(answered: true)], answers: true)
        rig.settings.extensionsEnabled = true
        rig.settings.extensionsCheckGitHubUpdates = true
        rig.schedule.apply()
        try await rig.waitFor { rig.waits.count == 2 }
        #expect(rig.waits.dropFirst().first == ExtensionGitHubUpdateSchedule.interval)
        rig.schedule.stop()
    }

    /// Settings answered while the retry waited, so the schedule goes back to its daily rhythm.
    @Test func aRetryIsMootOnceAnythingElseGotAnAnswer() async throws {
        let rig = try ScheduleRig(outcomes: [.init(answered: false)], answers: false, answeredElsewhere: true)
        rig.settings.extensionsEnabled = true
        rig.settings.extensionsCheckGitHubUpdates = true
        rig.schedule.apply()
        try await rig.waitFor { rig.waits.count == 2 }
        #expect(rig.waits.dropFirst().first == ExtensionGitHubUpdateSchedule.interval)
        rig.schedule.stop()
    }

    @Test func pruningDropsOnlyWhatWasTrackedBeforeTheScanAndIsGone() throws {
        let directory = try ScratchDirectory("github-installs")
        let store = Self.store(in: directory)
        store.record(Self.root, commitSHA: "aaa", etag: nil, for: "deleted")
        store.record(Self.root, commitSHA: "bbb", etag: nil, for: "kept")
        let before = Set(store.entries.keys)
        store.record(Self.folder, commitSHA: "ccc", etag: nil, for: "installedDuringScan")
        store.prune(before, keeping: ["kept"])
        #expect(Set(store.entries.keys) == ["kept", "installedDuringScan"])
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
        // Shortcuts and the icon are keyed by the manifest name, which an update keeps.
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

/// Hands out the outcomes in order, then waits forever, so a suite sees each step of the loop.
@MainActor
private final class ScheduleRig {
    let scratch: ScratchDefaults
    let settings: AppSettings
    private(set) var waits: [TimeInterval] = []
    private(set) var announced: [Set<String>] = []
    private(set) var schedule: ExtensionGitHubUpdateSchedule!
    private var outcomes: [ExtensionManager.GitHubCheckOutcome]
    private var lastAnswered: Date?

    /// `answers` records an answered check as the manager does; `answeredElsewhere` as Settings would.
    init(
        outcomes: [ExtensionManager.GitHubCheckOutcome], answers: Bool = false,
        answeredElsewhere: Bool = false
    ) throws {
        self.outcomes = outcomes
        scratch = try ScratchDefaults("github-schedule")
        settings = AppSettings(defaults: scratch.defaults, domain: scratch.name)
        let fixedNow = Date(timeIntervalSinceReferenceDate: 1_000_000)
        schedule = ExtensionGitHubUpdateSchedule(
            settings: settings,
            hooks: .init(
                check: { [weak self] in
                    guard let self, !self.outcomes.isEmpty else { return .init() }
                    let outcome = self.outcomes.removeFirst()
                    if (answers && outcome.answered) || answeredElsewhere { self.lastAnswered = fixedNow }
                    return outcome
                },
                lastAnsweredCheck: { [weak self] in self?.lastAnswered },
                announce: { [weak self] in self?.announced.append($0) }),
            now: { fixedNow },
            wait: { [weak self] delay in
                guard let self else { return }
                self.waits.append(delay)
                // The first wait passes; later ones hold the loop still for the suite to look.
                if self.waits.count > 1 { try await Task.sleep(for: .seconds(3600)) }
            })
    }

    func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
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

    typealias Responder = @Sendable (URLRequest) -> Answer?

    /// One slot per fixture, found by the header its session adds, so parallel tests never collide.
    struct Slot: Sendable {
        let respond: Responder
        var requests: [URLRequest] = []
    }

    static let slots = Mutex<[String: Slot]>([:])
    static let header = "X-Tinycast-Fixture"

    let id: String
    let client: ExtensionStoreClient

    init(_ respond: @escaping Responder) {
        let id = UUID().uuidString
        self.id = id
        Self.slots.withLock { $0[id] = Slot(respond: respond) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GitHubProtocol.self]
        configuration.httpAdditionalHeaders = [Self.header: id]
        client = ExtensionStoreClient(session: URLSession(configuration: configuration))
    }

    var requests: [URLRequest] { Self.slots.withLock { $0[id]?.requests ?? [] } }
}

private final class GitHubProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: GitHubFixture.header) ?? ""
        let respond = GitHubFixture.slots.withLock { slots -> GitHubFixture.Responder? in
            slots[id]?.requests.append(request)
            return slots[id]?.respond
        }
        guard let answer = respond?(request), let url = request.url,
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
