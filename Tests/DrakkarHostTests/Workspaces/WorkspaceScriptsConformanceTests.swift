import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// `workspace.script.*` and `workspace.teardown.*`: what every host does the same when a client runs a workspace's
/// setup and teardown on it.
extension HostSuites.HostConformanceTests {
    /// A repository with one commit on the host's machine, as a project whose main checkout is also where its
    /// commands run.
    private func scriptsProject(on host: any HostUnderTest, client: HostClient) async throws -> GitFixture {
        try await repository(with: HostGitClient(client: client), on: host)
    }

    @Test(arguments: HostKind.allCases)
    func setupRunsOnTheHostAndTellsItsStart(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let scripts = HostWorkspaceMaker(client: client)
        let repo = try await scriptsProject(on: host, client: client)
        var preferences = ProjectPreferences(root: repo.repository)
        preferences.setupCommand = "echo \"ready in $DRAKKAR_WORKSPACE\""

        let started = Mutex<[String]>([])
        let request = ScriptRequest(
            script: .setup,
            workspace: repo.repository,
            project: repo.repository,
            preferences: preferences,
            variables: .given(name: "login-form", ports: nil, groupPorts: nil, projects: nil)
        )
        let ran = try #require(try await scripts.run(request) { command in started.withLock { $0.append(command) } })
        #expect(ran.outcome.succeeded)
        #expect(ran.run.output == "ready in login-form")
        #expect(started.withLock { $0 } == ["echo \"ready in $DRAKKAR_WORKSPACE\""])

        var none = request
        none.id = UUID()
        none.script = .fullSetup
        #expect(try await scripts.run(none) { _ in } == nil)
        #expect(try await !scripts.holdsCopiedDrakkarFolder(repo.repository))
    }

    @Test(arguments: HostKind.allCases)
    func aStoppedCallerStopsTheSetupOnTheHost(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let scripts = HostWorkspaceMaker(client: client)
        let repo = try await scriptsProject(on: host, client: client)
        var preferences = ProjectPreferences(root: repo.repository)
        preferences.setupCommand = "echo up; exec sleep 60"

        let started = Mutex(false)
        let request = ScriptRequest(
            script: .setup,
            workspace: repo.repository,
            project: repo.repository,
            preferences: preferences,
            variables: .marker(projects: nil)
        )
        let running = Task { try await scripts.run(request) { _ in started.withLock { $0 = true } } }
        #expect(await eventually { started.withLock { $0 } })
        running.cancel()
        let ran = try #require(try await running.value)
        guard case .cancelled = ran.outcome else {
            Issue.record("The setup was not stopped: \(ran.outcome)")
            return
        }
        #expect(ran.run.result == .cancelled)
    }

    @Test(arguments: HostKind.allCases)
    func aTeardownIsReadiedAndRunLaterOnTheHost(kind: HostKind) async throws {
        let host = try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let scripts = HostWorkspaceMaker(client: client)
        let repo = try await scriptsProject(on: host, client: client)
        var preferences = ProjectPreferences(root: repo.repository)
        preferences.teardownCommand = "echo \"bye $DRAKKAR_PROJECTS\""
        let request = ScriptRequest(
            script: .teardown,
            workspace: repo.repository,
            project: repo.repository,
            preferences: preferences,
            variables: .marker(projects: ["api", "web"])
        )

        let readied = try await scripts.readyTeardown(request, workspaceName: "login-form")
        guard case .readied(let teardown, let setAside) = readied else {
            Issue.record("No teardown readied: \(readied)")
            return
        }
        #expect(setAside == nil)
        #expect(teardown.workspace == "login-form")
        #expect(teardown.approvedFiles == nil)
        let ran = try await scripts.runReadied(teardown, in: repo.repository, limit: .seconds(120))
        #expect(ran.outcome.succeeded)
        #expect(ran.run.output.hasPrefix("bye "))

        preferences.teardownCommand = nil
        let nothing = ScriptRequest(
            script: .teardown,
            workspace: repo.repository,
            project: repo.repository,
            preferences: preferences,
            variables: .marker(projects: nil)
        )
        #expect(try await scripts.readyTeardown(nothing, workspaceName: "login-form") == .none)
    }
}
