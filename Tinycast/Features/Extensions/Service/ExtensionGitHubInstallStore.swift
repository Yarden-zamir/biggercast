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
        /// The latest commit already announced, so a relaunch never announces it twice.
        var announcedSHA: String?

        var isBehind: Bool {
            guard let installedSHA, let latestSHA else { return false }
            return installedSHA != latestSHA
        }

        var needsAnnouncing: Bool { isBehind && announcedSHA != latestSHA }

        /// A failed or rate-limited check changes nothing, so a flaky network never invents an update.
        mutating func apply(_ check: ExtensionGitHubSource.CommitCheck) {
            guard case .latest(let sha, let etag) = check else { return }
            latestSHA = sha
            self.etag = etag
            if installedSHA == nil { installedSHA = sha }
        }

        /// The same install it was asked about, so an answer about a replaced one is dropped.
        func isSameInstall(as other: Entry) -> Bool {
            source == other.source && installedSHA == other.installedSHA
        }
    }

    private struct File: Codable, Equatable {
        var entries: [String: Entry] = [:]
        /// The last check GitHub answered (200 or 304); a failed one leaves it.
        var lastAnsweredCheck: Date?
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

    var lastAnsweredCheck: Date? { file.lastAnsweredCheck }

    func record(_ source: ExtensionGitHubSource, commitSHA: String?, etag: String?, for name: String) {
        update {
            $0.entries[name] = Entry(
                source: source, installedSHA: commitSHA, latestSHA: commitSHA, etag: etag)
        }
    }

    func forget(_ name: String) {
        update { $0.entries[name] = nil }
    }

    /// Applied only while `name` is still the install the request was made for.
    func apply(_ check: ExtensionGitHubSource.CommitCheck, for name: String, askedAbout asked: Entry) {
        update { file in
            guard let current = file.entries[name], current.isSameInstall(as: asked) else { return }
            file.entries[name]?.apply(check)
        }
    }

    /// Returns the names newly behind, marking them so the same commit is never announced again.
    func takeUnannounced(among names: Set<String>) -> Set<String> {
        var taken: Set<String> = []
        update { file in
            for (name, entry) in file.entries where names.contains(name) && entry.needsAnnouncing {
                file.entries[name]?.announcedSHA = entry.latestSHA
                taken.insert(name)
            }
        }
        return taken
    }

    /// Drops entries tracked before a scan that are no longer installed, as after a manual delete.
    func prune(_ candidates: Set<String>, keeping installed: Set<String>) {
        update { file in
            for name in candidates.subtracting(installed) { file.entries[name] = nil }
        }
    }

    func recordAnsweredCheck(at date: Date) {
        update { $0.lastAnsweredCheck = date }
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
