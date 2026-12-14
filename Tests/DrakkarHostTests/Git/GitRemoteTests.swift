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
        let git = CLIGitClient(
            runner: TempRepository.runner,
            remoteEnvironment: { _ in ["GIT_SSH_COMMAND": "'\(ssh)'"] }
        )

        await #expect(throws: GitError.self) { try await git.fetch(in: repo.url) }
        await #expect(throws: GitError.self) { try await git.fetchRemoteBranch("main", remote: "origin", in: repo.url) }
        await #expect(throws: GitError.self) {
            try await git.pull(.fastForward, from: UpstreamRef(remote: "origin", branch: "main"), in: repo.url)
        }
        await #expect(throws: GitError.self) { try await git.push(PushRequest(branch: "main"), in: repo.url) }
        let tip = try await repo.git("rev-parse", "HEAD")
        await #expect(throws: GitError.self) {
            try await git.deleteRemoteBranch("old", remote: "origin", at: tip, in: repo.url)
        }

        let lines = try String(contentsOfFile: calls, encoding: .utf8).split(separator: "\n")
        #expect(lines.filter { $0.contains("git-upload-pack") }.count == 3)
        #expect(lines.filter { $0.contains("git-receive-pack") }.count == 2)
    }

    @Test("Fetch and push run with git's words in English, which their failures are read from")
    func remoteCommandsRunInEnglish() async throws {
        let repo = try await TempRepository()
        try await repo.git("commit", "--allow-empty", "--quiet", "-m", "first")
        try await repo.git("remote", "add", "origin", "git@example.invalid:team/project.git")
        let tools = try TempFolder()
        let locales = tools.url.appending(path: "locale.log").path(percentEncoded: false)
        let ssh = try tools.writeProgram("#!/bin/sh\necho \"$LC_ALL\" >> '\(locales)'\nexit 1\n", to: "ssh")
            .path(percentEncoded: false)
        let git = CLIGitClient(
            runner: TempRepository.runner,
            remoteEnvironment: { _ in ["GIT_SSH_COMMAND": "'\(ssh)'"] }
        )

        await #expect(throws: GitError.self) { try await git.fetch(in: repo.url) }
        await #expect(throws: GitError.self) { try await git.push(PushRequest(branch: "main"), in: repo.url) }

        let lines = try String(contentsOfFile: locales, encoding: .utf8).split(separator: "\n")
        #expect(lines == ["C", "C"])
    }

    @Test("A repository's own core.sshCommand beats the host's way to ssh; one without takes the host's")
    func repositorysOwnSSHCommandWins() async throws {
        let tools = try TempFolder()
        let own = tools.url.appending(path: "own.log").path(percentEncoded: false)
        let hosts = tools.url.appending(path: "host.log").path(percentEncoded: false)
        let ownSSH = try tools.writeProgram("#!/bin/sh\necho \"$*\" >> '\(own)'\nexit 1\n", to: "own-ssh")
            .path(percentEncoded: false)
        let bin = tools.url.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        _ = try tools.writeProgram("#!/bin/sh\necho \"$*\" >> '\(hosts)'\nexit 1\n", to: "bin/ssh")
        let home = tools.url.path(percentEncoded: false)
        let path = bin.path(percentEncoded: false) + ":" + (TestProcesses.environment["PATH"] ?? "/usr/bin:/bin")
        let access = GitAccess(
            home: home,
            keyComment: "drakkar-host@test",
            runner: TestProcesses(),
            variables: { ["HOME": home, "PATH": path] },
            hostEnvironment: [:],
            log: .silent
        )
        let git = CLIGitClient(
            runner: TempRepository.runner,
            remoteEnvironment: { await access.remoteEnvironment(in: $0) }
        )

        let configured = try await TempRepository()
        try await configured.git("remote", "add", "origin", "git@example.invalid:team/project.git")
        try await configured.git("config", "core.sshCommand", "'\(ownSSH)'")
        await #expect(throws: GitError.self) { try await git.fetch(in: configured.url) }
        #expect(try String(contentsOfFile: own, encoding: .utf8).contains("git-upload-pack"))
        #expect(!FileManager.default.fileExists(atPath: hosts))

        let plain = try await TempRepository()
        try await plain.git("remote", "add", "origin", "git@example.invalid:team/project.git")
        await #expect(throws: GitError.self) { try await git.fetch(in: plain.url) }
        let hostCall = try String(contentsOfFile: hosts, encoding: .utf8)
        #expect(hostCall.contains("git-upload-pack"))
        #expect(hostCall.contains("IdentityFile=\(home)/.ssh/id_ed25519"))
        let ownCalls = try String(contentsOfFile: own, encoding: .utf8).split(separator: "\n")
        #expect(ownCalls.filter { $0.contains("git-upload-pack") }.count == 1)
    }
}
