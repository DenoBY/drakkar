import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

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

    @Test("Fetch, pull, push and a remote branch's delete reach the remote with the client's remote environment")
    func remoteCommandsTakeTheRemoteEnvironment() async throws {
        let repo = try await TempRepository()
        try await repo.git("commit", "--allow-empty", "--quiet", "-m", "first")
        try await repo.git("remote", "add", "origin", "git@example.invalid:team/project.git")
        let tools = try TempFolder()
        let calls = tools.url.appending(path: "ssh.log").path(percentEncoded: false)
        let ssh = try tools.writeProgram("#!/bin/sh\necho \"$*\" >> '\(calls)'\nexit 1\n", to: "ssh")
            .path(percentEncoded: false)
        let git = CLIGitClient(runner: TempRepository.runner, remoteEnvironment: { ["GIT_SSH_COMMAND": "'\(ssh)'"] })

        await #expect(throws: GitError.self) { try await git.fetch(in: repo.url) }
        await #expect(throws: GitError.self) { try await git.fetchRemoteBranch("main", remote: "origin", in: repo.url) }
        await #expect(throws: GitError.self) {
            try await git.pull(.fastForward, from: UpstreamRef(remote: "origin", branch: "main"), in: repo.url)
        }
        await #expect(throws: GitError.self) { try await git.push(PushRequest(branch: "main"), in: repo.url) }
        await #expect(throws: GitError.self) { try await git.deleteRemoteBranch("old", remote: "origin", in: repo.url) }

        let lines = try String(contentsOfFile: calls, encoding: .utf8).split(separator: "\n")
        #expect(lines.filter { $0.contains("git-upload-pack") }.count == 3)
        #expect(lines.filter { $0.contains("git-receive-pack") }.count == 2)
    }
}
