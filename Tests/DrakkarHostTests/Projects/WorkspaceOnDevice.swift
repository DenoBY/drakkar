import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

final class WorkspaceOnDevice: @unchecked Sendable {
    static let agent = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"

    let repository: TempRepository
    let terminals = PlayedAgentTerminals()
    let host: InProcessHost
    let window: HostClient
    let phone: HostClient
    let shop: ProjectID
    let folder: URL
    let address: WorkspaceAddress

    var projects: HostProjects { HostProjects(client: phone) }
    var readme: URL { folder.appending(path: "README.md") }
    var name: String { folder.lastPathComponent }

    init(role: HostEngine.Role, processes: any ProcessRunner = TestProcesses()) async throws {
        repository = try await TempRepository()
        try Data("shop\n".utf8).write(to: repository.url.appending(path: "README.md"))
        try await repository.git("add", ".")
        try await repository.git("commit", "--quiet", "-m", "First")
        host = InProcessHost(
            role: role,
            platform: RecordingPlatform(processes: processes, terminals: terminals),
            agent: .fake,
            agents: AgentRegistry(AgentDefinitions.known.registry.all + [FakeAgent().profile]),
            liveSessions: { AsyncStream { _ in } }
        )
        window = try await host.client(as: .window)
        phone = try await host.client(as: .device(HostEngine.DeviceID(rawValue: "one")))
        let entry = WindowProjects.Entry(
            id: ProjectID(),
            name: "Shop",
            path: repository.url,
            lastOpened: nil,
            isOpen: true
        )
        shop = entry.id
        try await HostProjects(client: window).tell(WindowProjects(projects: [entry], agents: [.fake]))
        let maker = HostWorkspaceMaker(client: window)
        let layout = try await maker.layout(
            for: repository.url,
            root: repository.sibling("workspaces"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        folder = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: repository.url,
            layout: layout,
            preferences: ProjectPreferences(root: repository.url),
            events: { _ in }
        ).workspace.path
        let made = try await HostProjects(client: window).workspaces(of: shop).compactMap(\.id)
        address = .workspace(project: shop, id: try #require(made.first))
    }

    func startAgent() async throws {
        let session = TerminalSessionID(rawValue: Self.agent)
        terminals.running.withLock {
            $0 = [TerminalSessionInfo(sessionId: session, startedAt: Timestamp(Date(timeIntervalSince1970: 0)))]
        }
        let workspace = AgentWorkspace(project: PathKey.plain(repository.url), folder: PathKey.plain(folder))
        _ = try await window.call(
            .agentStart,
            AgentStartParams.fake(AgentPlacement(agentID: Self.agent, workspace: workspace))
        )
        await tell(.sessionStarted)
        await tell(.prompt("go on"))
    }

    func tell(_ moment: AgentUnderTest.Moment) async {
        _ = await host.engine.receiveHook(
            AgentUnderTest.fake.request(moment, session: "s1", pane: Self.agent)
        )
    }

    func facts() async throws -> WorkspaceDeleteFacts {
        guard case .facts(let facts) = try await projects.deleteFacts(of: address) else {
            throw HostError.notFound
        }
        return facts
    }

    func delete(_ agreed: WorkspaceDeleteAgreement, key: UUID = UUID()) async throws -> WorkspaceDeleteAnswer {
        let call = ProjectsCall.deleteWorkspace(address, agreed: agreed)
        let method = RPCMethod<ProjectsCall, StreamedAnswer>(call.method, changesState: true)
        let opened = try await phone.open(method, call, requestKey: key)
        return try await StreamedAnswer.read(WorkspaceDeleteAnswer.self, from: opened.stream)
    }

    var isThere: Bool { FileManager.default.fileExists(atPath: readme.path(percentEncoded: false)) }
}
