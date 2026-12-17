import Foundation
import Testing

@testable import Tinycast

struct NodeScript {
    // Fork: resolve the login shell’s Node once. Each stub still owns its process and directory.
    private static let lookup = Task { await ExecutableLocator.locate("node") }

    static func runtime() async throws -> URL {
        try #require(await lookup.value, "the stub needs Node")
    }

    let executable: URL
    let node: URL

    /// A test host inherits no shell PATH, so a launch that leads with this folder finds `node`.
    init(_ fixture: String, in scratch: ScratchDirectory, named name: String) async throws {
        let bin = scratch.url.appending(path: "bin", directoryHint: .isDirectory)
        executable = bin.appending(path: name)
        node = bin.appending(path: "node")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Fixture.url(fixture), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let found = try await Self.runtime()
        try FileManager.default.createSymbolicLink(at: node, withDestinationURL: found)
    }
}
