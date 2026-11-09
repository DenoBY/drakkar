import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation

/// A folder for a repository the host under test works in, deleted with the value.
///
/// The host reaches it by its path: the in-process host shares this machine's disk.
final class GitFixture: Sendable {
    let root: URL
    let repository: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-host-git-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Git prints real paths: on macOS /var is a link to /private/var.
        root = base.resolvingSymlinksInPath()
        repository = root.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// Writes `text` to `path` of the repository.
    func write(_ path: String, _ text: String) throws {
        let file = repository.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// Runs git in the repository on this machine, for what the host has no call for.
    @discardableResult
    func git(_ arguments: String...) async throws -> String {
        let result = try await TestProcesses().run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: repository)
        )
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: arguments.first ?? "",
                status: result.status,
                message: result.stderrText
            )
        }
        return result.stdoutText.trimming(.whitespacesAndNewlines)
    }
}

extension HostSuites.HostConformanceTests {
    /// The git of `host` behind a connected client of its build.
    func git(of host: any HostUnderTest) async throws -> HostGitClient {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        return HostGitClient(client: client)
    }

    /// A repository on `main` with one commit of `README.md`, made through the host's git.
    func repository(with git: HostGitClient) async throws -> GitFixture {
        let fixture = try GitFixture()
        try await git.initRepository(at: fixture.repository)
        try await fixture.git("symbolic-ref", "HEAD", "refs/heads/main")
        try fixture.write("README.md", "hello\n")
        try await git.add(paths: ["README.md"], in: fixture.repository)
        _ = try await git.commit(message: "First", paths: [], amend: false, in: fixture.repository)
        return fixture
    }
}
