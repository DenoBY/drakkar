import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// A server's own git access, `gitAccess.*`, on this machine's programs in a home of the test's: its key, the commits'
/// identity, and which remotes it checks.
@Suite(.hangGuard)
struct GitAccessTests {
    let home: URL
    /// Kept for the test: the client's calls go to it in memory.
    let engine: HostEngine
    let access: HostGitAccess

    init() async throws {
        home = try LocalDisk().makeFolder(named: "git-access-home")
        let home = home.path(percentEncoded: false)
        let gitAccess = GitAccess(
            home: home,
            keyComment: "drakkar-host@test",
            runner: TestProcesses(),
            variables: { ["HOME": home, "GIT_CONFIG_GLOBAL": home + "/.gitconfig"] },
            hostEnvironment: [:],
            log: InProcessHost.systemPlatform.log
        )
        engine = HostEngine.serverForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: InProcessHost.systemPlatform,
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                registry: AgentRegistry([])
            ),
            gitAccess: gitAccess
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test-build",
                client: ClientInfo(kind: .mac, id: "git-access", name: "Git access"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        access = HostGitAccess(client: client)
    }

    @Test func keyIsMadeOnceInTheHomesSSHFolderPrivateToTheUser() async throws {
        let before = try await access.status()
        #expect(before.key == nil)
        let key = try await access.createKey()
        #expect(key.publicKey.hasPrefix("ssh-ed25519 "))
        #expect(key.publicKey.hasSuffix(" drakkar-host@test"))
        let file = home.appending(path: ".ssh/id_ed25519").path(percentEncoded: false)
        let attributes = try FileManager.default.attributesOfItem(atPath: file)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: home.appending(path: ".ssh").path)
        #expect((folder[.posixPermissions] as? Int) == 0o700)
        // A second call keeps the key a hosting may already have.
        #expect(try await access.createKey() == key)
        #expect(try await access.status().key == key)
        // A key whose public file went is read from the private one.
        try FileManager.default.removeItem(atPath: file + ".pub")
        let derived = try await access.status().key?.publicKey.split(separator: " ").prefix(2)
        #expect(derived == key.publicKey.split(separator: " ").prefix(2))
    }

    @Test func keyAskedForByCallersAtOnceIsMadeOnceForAll() async throws {
        let runner = KeyMakings()
        let root = home.path(percentEncoded: false)
        let gitAccess = GitAccess(
            home: root,
            keyComment: "drakkar-host@test",
            runner: runner,
            variables: { ["HOME": root] },
            hostEnvironment: [:],
            log: InProcessHost.systemPlatform.log
        )
        let keys = try await withThrowingTaskGroup(of: GitAccessKey.self) { group in
            for _ in 0..<4 { group.addTask { try await gitAccess.createKey() } }
            return try await group.reduce(into: Set<GitAccessKey>()) { $0.insert($1) }
        }
        #expect(keys.count == 1)
        #expect(runner.made.withLock { $0 } == 1)
    }

    @Test func keyThatTakesAPassphraseStaysTheUsersAndIsNoKeyOfTheHosts() async throws {
        let folder = home.appending(path: ".ssh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "id_ed25519").path(percentEncoded: false)
        let made = try await TestProcesses().run(
            ProcessRequest(executable: "ssh-keygen", arguments: ["-q", "-t", "ed25519", "-N", "secret", "-f", file])
        )
        #expect(made.status == 0)
        try FileManager.default.removeItem(atPath: file + ".pub")
        let before = try Data(contentsOf: URL(filePath: file))
        #expect(try await access.status().key == nil)
        await #expect(throws: HostError.refused(.keyWithPassphrase)) { try await access.createKey() }
        #expect(try Data(contentsOf: URL(filePath: file)) == before)
    }

    @Test func identityFillsOnlyWhatTheGlobalConfigLacks() async throws {
        #expect(try await access.status().identity == GitIdentity(name: nil, email: nil))
        try Data("[user]\n\temail = own@example.com\n".utf8).write(to: home.appending(path: ".gitconfig"))
        let set = try await access.setIdentity(name: "Mac User", email: "mac@example.com")
        #expect(set == GitIdentity(name: "Mac User", email: "own@example.com"))
        #expect(try await access.status().identity == set)
        // Change… of Settings › Machines replaces what is there.
        let changed = try await access.setIdentity(name: "Other", email: "other@example.com", replacing: true)
        #expect(changed == GitIdentity(name: "Other", email: "other@example.com"))
        await #expect(throws: HostError.refused(.invalidIdentity)) {
            try await access.setIdentity(name: "Two\nLines", email: "a@b.c")
        }
        await #expect(throws: HostError.refused(.invalidIdentity)) {
            try await access.setIdentity(name: "Name", email: "  ")
        }
    }

    @Test func failuresLogNoPathOfTheHostsInTheClear() async throws {
        let platform = RecordingPlatform()
        let root = home.path(percentEncoded: false)
        // A home that is a file: its ~/.ssh cannot be made.
        let fileHome = root + "/not-a-folder"
        try Data().write(to: URL(filePath: fileHome))
        let noFolder = GitAccess(
            home: fileHome,
            keyComment: "drakkar-host@test",
            runner: TestProcesses(),
            hostEnvironment: [:],
            log: platform.log
        )
        await #expect(throws: HostError.internal) { try await noFolder.createKey() }
        // A global config in a folder that is not there: git names its path as it refuses.
        let noConfig = GitAccess(
            home: root,
            keyComment: "drakkar-host@test",
            runner: TestProcesses(),
            variables: { ["HOME": root, "GIT_CONFIG_GLOBAL": root + "/missing/.gitconfig"] },
            hostEnvironment: [:],
            log: platform.log
        )
        await #expect(throws: HostError.internal) { try await noConfig.setIdentity(name: "Mac User", email: "m@e.c") }
        #expect(platform.errors.count == 2)
        #expect(platform.errors.allSatisfy { !$0.contains(root) }, "\(platform.errors)")
    }

    @Test(arguments: [
        "", "-uhost", "/srv/repo.git", "./repo", "file:///srv/repo.git", "ext::sh -c id", "repo", "a b:c",
    ])
    func remoteThatIsNoHostingsAddressIsRefused(_ remote: String) async {
        await #expect(throws: HostError.refused(.invalidRemote)) { try await access.status(checking: remote) }
    }

    @Test func addressesOfHostingsAreRemotes() {
        for remote in [
            "https://github.com/a/b.git", "ssh://git@github.com/a/b.git", "git@github.com:a/b.git",
            "gitlab.com:a/b", "git://example.com/b", "HTTP://example.com/b",
        ] {
            #expect(GitRemoteAddress.isRemote(remote), "\(remote)")
        }
        for remote in ["https://", "git@github.com:", "/a:b", "ftp://example.com/b"] {
            #expect(!GitRemoteAddress.isRemote(remote), "\(remote)")
        }
    }

    @Test func whatGitSaysTellsWhyARemoteIsNotReached() {
        #expect(GitRemoteAccess.reading(status: 0, errors: "") == .reachable)
        let key = "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository."
        #expect(GitRemoteAccess.reading(status: 128, errors: key) == .denied(message: key))
        let https = "fatal: could not read Username for 'https://github.com': terminal prompts disabled"
        #expect(GitRemoteAccess.reading(status: 128, errors: https) == .denied(message: https))
        let host = "fatal: unable to access 'https://nowhere.invalid/': Could not resolve host: nowhere.invalid"
        #expect(GitRemoteAccess.reading(status: 128, errors: host) == .unreachable(message: host))
        #expect(GitRemoteAccess.reading(status: 1, errors: "fatal: odd\n") == .failed(message: "fatal: odd"))
        let advice = "\nPlease make sure you have the correct access rights\nand the repository exists.\n"
        let closed = "Connection closed by 10.0.0.1 port 22\nfatal: Could not read from remote repository.\n"
        #expect(
            GitRemoteAccess.reading(status: 128, errors: closed + advice)
                == .denied(
                    message: "Connection closed by 10.0.0.1 port 22\nfatal: Could not read from remote repository."
                )
        )
        let tunnel = "fatal: unable to access 'https://nowhere.invalid/a.git/': CONNECT tunnel failed, response 503"
        #expect(GitRemoteAccess.reading(status: 128, errors: tunnel) == .unreachable(message: tunnel))
        let firstTime = "Warning: Permanently added 'github.com' (ED25519) to the list of known hosts.\n" + key
        #expect(GitRemoteAccess.reading(status: 128, errors: firstTime) == .denied(message: key))
        let noSSH = "sh: line 0: ssh: not found\nfatal: Could not read from remote repository.\n"
        guard case .failed = GitRemoteAccess.reading(status: 128, errors: noSSH + advice) else {
            Issue.record("A machine without ssh reads as a refusal")
            return
        }
    }

    @Test func aHostingsSSHGreetingTellsWhetherItTakesTheKey() {
        let github = "Hi deno! You've successfully authenticated, but GitHub does not provide shell access.\n"
        #expect(GitRemoteAccess.greeting(status: 1, output: github) == .reachable)
        #expect(GitRemoteAccess.greeting(status: 0, output: "Welcome to GitLab, @deno!\n") == .reachable)
        let bitbucket =
            "authenticated via ssh key.\n\nYou can use git to connect to Bitbucket. Shell access is disabled\n"
        #expect(GitRemoteAccess.greeting(status: 0, output: bitbucket) == .reachable)
        #expect(GitRemoteAccess.greeting(status: 0, output: "logged in as deno.\n") == .reachable)
        let firstTime = "Warning: Permanently added 'github.com' (ED25519) to the list of known hosts.\n"
        let denied = "git@github.com: Permission denied (publickey)."
        #expect(GitRemoteAccess.greeting(status: 255, output: firstTime + denied) == .denied(message: denied))
        let host = "ssh: Could not resolve hostname gitlab.com: Name or service not known"
        #expect(GitRemoteAccess.greeting(status: 255, output: host) == .unreachable(message: host))
        let silent = GitRemoteAccess.greeting(status: 0, output: "")
        #expect(silent == .failed(message: "ssh ended with 0 and no greeting."))
    }

    @Test func onlyTheHostingsThatGreetAreAskedBySSH() async throws {
        await #expect(throws: HostError.refused(.invalidRemote)) { try await access.checkHosting("git.example.com") }
        await #expect(throws: HostError.refused(.invalidRemote)) { try await access.checkHosting("-oProxyCommand=x") }
    }
}

/// This machine's programs, counting the runs of ssh-keygen that make a key.
private final class KeyMakings: ProcessRunner {
    let made = Mutex(0)
    private let programs = TestProcesses()

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        if request.executable == "ssh-keygen", request.arguments.contains("-t") { made.withLock { $0 += 1 } }
        return programs.stream(request)
    }
}
