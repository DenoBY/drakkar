import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation

/// A folder for a repository the host under test works in, on the host's machine.
///
/// The host reaches it by its path there. A folder on this machine is deleted with the value; a container's goes
/// with the container.
final class GitFixture: Sendable {
    let disk: any TestDisk
    let root: URL
    let repository: URL

    init(on disk: any TestDisk) async throws {
        self.disk = disk
        root = try await disk.makeFolder(named: "drakkar-host-git")
        repository = root.appending(path: "repo", directoryHint: .isDirectory)
        try await disk.makeFolders(repository)
    }

    deinit {
        if disk is LocalDisk { try? FileManager.default.removeItem(at: root) }
    }

    /// Writes `text` to `path` of the repository.
    func write(_ path: String, _ text: String) async throws {
        try await disk.write(text, to: repository.appending(path: path))
    }

    /// Writes each text to its path of the repository, in one go however many there are.
    func write(_ files: [(path: String, text: String)]) async throws {
        try await disk.write(files.map { (repository.appending(path: $0.path), Data($0.text.utf8)) })
    }

    /// Runs git in the repository on the host's machine, for what the host has no call for.
    @discardableResult
    func git(_ arguments: String...) async throws -> String {
        let result = try await disk.run(["git"] + arguments, in: repository)
        guard result.status == 0 else {
            throw GitError.commandFailed(command: arguments.first ?? "", status: result.status, message: result.errors)
        }
        return result.output.trimming(.whitespacesAndNewlines)
    }
}

extension HostSuites.HostConformanceTests {
    /// The git of `host` behind a connected client of its build.
    func git(of host: any HostUnderTest) async throws -> HostGitClient {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        return HostGitClient(client: client)
    }

    /// A repository on `main` with one commit of `README.md`, made through the host's git on its machine.
    func repository(with git: HostGitClient, on host: any HostUnderTest) async throws -> GitFixture {
        let fixture = try await GitFixture(on: host.disk)
        try await git.initRepository(at: fixture.repository)
        try await fixture.git("symbolic-ref", "HEAD", "refs/heads/main")
        try await fixture.write("README.md", "hello\n")
        try await git.add(paths: ["README.md"], in: fixture.repository)
        _ = try await git.commit(message: "First", paths: [], amend: false, in: fixture.repository)
        return fixture
    }
}
