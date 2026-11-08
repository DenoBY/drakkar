import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("CLIGitClient remotes", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct GitRemoteTests {
    let git = TempRepository.client

    @Test("Reads a remote's URL; a missing remote gives nil")
    func remoteURL() async throws {
        let repo = try await TempRepository()
        #expect(try await git.remoteURL(name: "origin", in: repo.url) == nil)
        try await repo.git("remote", "add", "origin", "git@github.com:DenoBY/drakkar.git")
        #expect(try await git.remoteURL(name: "origin", in: repo.url) == "git@github.com:DenoBY/drakkar.git")
        #expect(try await git.remoteURL(name: "upstream", in: repo.url) == nil)
    }
}
