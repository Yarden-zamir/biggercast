import Foundation

/// Where each GitHub install came from, apart from the store versions iCloud Sync reads.
@MainActor
final class ExtensionGitHubInstallStore {
    struct Entry: Codable, Equatable, Sendable {
        let source: ExtensionGitHubSource
        /// Nil when the install couldn't learn its commit; the next answered check adopts the latest.
        var installedSHA: String?
        /// The newest commit GitHub reported for the folder, kept so a 304 still knows the answer.
        var latestSHA: String?
        var etag: String?

        var isBehind: Bool {
            guard let installedSHA, let latestSHA else { return false }
            return installedSHA != latestSHA
        }

        /// A failed or rate-limited check changes nothing, so a flaky network never invents an update.
        mutating func apply(_ check: ExtensionGitHubSource.CommitCheck) {
            guard case .latest(let sha, let etag) = check else { return }
            latestSHA = sha
            self.etag = etag
            if installedSHA == nil { installedSHA = sha }
        }
    }

    private struct File: Codable, Equatable {
        var entries: [String: Entry] = [:]
        var lastScheduledCheck: Date?
    }

    private let fileURL: URL
    private var file: File

    init(fileURL: URL) {
        self.fileURL = fileURL
        file =
            (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }
            ?? File()
    }

    var entries: [String: Entry] { file.entries }

    var lastScheduledCheck: Date? { file.lastScheduledCheck }

    func record(_ source: ExtensionGitHubSource, commitSHA: String?, for name: String) {
        update { $0.entries[name] = Entry(source: source, installedSHA: commitSHA, latestSHA: commitSHA) }
    }

    func forget(_ name: String) {
        update { $0.entries[name] = nil }
    }

    func apply(_ check: ExtensionGitHubSource.CommitCheck, for name: String) {
        update { $0.entries[name]?.apply(check) }
    }

    func recordScheduledCheck(at date: Date) {
        update { $0.lastScheduledCheck = date }
    }

    private func update(_ body: (inout File) -> Void) {
        var next = file
        body(&next)
        guard next != file else { return }
        file = next
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
