import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol ProjectsEngine: AreaEngine {
    func deleteFacts(of found: WorkspaceAddresses.Found, unsentNotes: Int) async throws(HostError)
        -> WorkspaceDeleteFactsAnswer
    func delete(
        _ found: WorkspaceAddresses.Found,
        agreed: WorkspaceDeleteAgreement,
        unsentNotes: Int,
        origin: String
    ) async throws(HostError) -> WorkspaceDeleteAnswer
    func undoDelete(_ id: UUID) async throws(HostError) -> WorkspaceUndoAnswer
    func countWorkNow() async
    func tellOpenTabs(_ tabs: OpenTabs?, from connection: ObjectIdentifier)
    func tellSetups(_ told: [ToldSetup], from connection: ObjectIdentifier) async
    func act(
        _ action: WorkspaceSetup.Action,
        onSetupOf found: WorkspaceAddresses.Found,
        by device: HostEngine.DeviceID?
    ) async throws(HostError)
}

extension HostEngine: ProjectsEngine {}

struct ProjectsService: CallService {
    let projects: EngineProjects
    let addresses: WorkspaceAddresses
    let agentWorktrees: AgentWorktrees
    let preferences: PreferencesStore
    let notes: ProjectFileStore<ReviewNotesFile>
    let engine: EngineReach<any ProjectsEngine>

    var group: String { "projects" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(ProjectsCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .list:
            return .streamed(await projects.list())
        case .workspaces(let project):
            return .streamed(try await workspaces(of: project))
        case .agentWorktrees(let address):
            return .streamed(try await agentWorktrees.worktrees(under: address))
        case .tell, .tellTabs, .tellSetups:
            try await takeTold(request, call)
            return .value(Empty())
        case .deleteFacts, .deleteWorkspace, .undoDelete, .renameWorkspace, .actOnSetup:
            return try await answerMenu(request, call)
        }
    }

    private func takeTold(_ request: ProjectsCall, _ call: HostCall) async throws {
        switch request {
        case .tell(let told):
            guard call.peer == .window else { throw HostError.unauthorized }
            if projects.changed(to: told) { call.changed(.workspaces, key: "") }
        case .tellTabs(let tabs):
            guard call.peer.appliesWindowActions else { throw HostError.unauthorized }
            await (try engine()).tellOpenTabs(tabs, from: ObjectIdentifier(call.connection))
        case .tellSetups(let setups):
            guard call.peer == .window else { throw HostError.unauthorized }
            await (try engine()).tellSetups(setups, from: ObjectIdentifier(call.connection))
        default:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }

    private func answerMenu(_ request: ProjectsCall, _ call: HostCall) async throws -> CallReply {
        switch request {
        case .deleteFacts(let address):
            let found = try await addresses.find(address)
            let notes = await unsentNotes(on: found)
            return .streamed(try await (try engine()).deleteFacts(of: found, unsentNotes: notes))
        case .deleteWorkspace(let address, let agreed):
            let found = try await addresses.find(address)
            let notes = await unsentNotes(on: found)
            return .streamed(
                try await (try engine()).delete(found, agreed: agreed, unsentNotes: notes, origin: call.origin)
            )
        case .undoDelete(let id):
            return .streamed(try await (try engine()).undoDelete(id))
        case .renameWorkspace(let address, let name):
            try await rename(try await addresses.find(address), to: try GivenName(name), call)
            return .value(Empty())
        case .actOnSetup(let address, let action):
            let found = try await addresses.find(address)
            try await (try engine()).act(action, onSetupOf: found, by: call.peer.device)
            return .value(Empty())
        case .list, .workspaces, .agentWorktrees, .tell, .tellTabs, .tellSetups:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }

    private func workspaces(of id: ProjectID) async throws(HostError) -> [ProjectWorkspace] {
        let project = try await addresses.read(id)
        let counts = await agentWorktrees.counts(in: project)
        return ([project.main] + project.workspaces).map { workspace in
            var shown = ProjectWorkspace(workspace, of: project)
            shown.agentWorktrees = counts[workspace.key]
            return shown
        }
    }

    private func unsentNotes(on found: WorkspaceAddresses.Found) async -> Int {
        await notes.content(of: found.project.key).copies[found.workspace.key]?.notes.count ?? 0
    }

    private func rename(_ found: WorkspaceAddresses.Found, to name: GivenName, _ call: HostCall)
        async throws(HostError)
    {
        let (root, workspace) = (found.project.root, found.workspace)
        guard workspace.isWorkspace else { throw .notFound }
        let ownName = workspace.group?.name ?? workspace.entry?.marker?.name ?? workspace.path.lastPathComponent
        do {
            try await preferences.rename(
                workspaceAt: workspace.path,
                of: root,
                to: name.text == ownName ? nil : name.text
            )
        } catch {
            DrakkarLog(.workspaces).error("A device's name of a workspace was not kept", error: error)
            throw .internal
        }
        for topic in [EventTopic.preferences, .workspaces] {
            call.changed(topic, key: root.path(percentEncoded: false), naming: true)
        }
        await (try engine()).countWorkNow()
    }
}
