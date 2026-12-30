import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HostProjects: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    package func list() async throws(HostError) -> HostProjectList {
        try await read(.list)
    }

    package func workspaces(of project: ProjectID) async throws(HostError) -> [ProjectWorkspace] {
        try await readEach(.workspaces(project: project))
    }

    package func tell(_ projects: WindowProjects) async throws(HostError) {
        let call = ProjectsCall.tell(projects)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    package func tell(_ tabs: OpenTabs?) async throws(HostError) {
        let call = ProjectsCall.tellTabs(tabs)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    package func tell(_ setups: [ToldSetup]) async throws(HostError) {
        let call = ProjectsCall.tellSetups(setups)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    package func act(_ action: WorkspaceSetup.Action, onSetupOf workspace: WorkspaceAddress) async throws(HostError) {
        let call = ProjectsCall.actOnSetup(workspace, action)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    package func agentWorktrees(under workspace: WorkspaceAddress) async throws(HostError) -> [AgentWorktree] {
        try await readEach(.agentWorktrees(under: workspace))
    }

    package func deleteFacts(of workspace: WorkspaceAddress) async throws(HostError) -> WorkspaceDeleteFactsAnswer {
        try await read(.deleteFacts(workspace))
    }

    package func delete(_ workspace: WorkspaceAddress, agreed: WorkspaceDeleteAgreement) async throws(HostError)
        -> WorkspaceDeleteAnswer
    {
        try await read(.deleteWorkspace(workspace, agreed: agreed))
    }

    package func undoDelete(_ id: UUID) async throws(HostError) -> WorkspaceUndoAnswer {
        try await read(.undoDelete(id: id))
    }

    package func rename(_ workspace: WorkspaceAddress, to name: String) async throws(HostError) {
        let call = ProjectsCall.renameWorkspace(workspace, name: name)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }

    private func readEach<Entry: Decodable>(_ call: ProjectsCall) async throws(HostError) -> [Entry] {
        let entries: [Lossy<Entry>] = try await read(call)
        return entries.compactMap(\.value)
    }

    private func read<Value: Decodable>(_ call: ProjectsCall) async throws(HostError) -> Value {
        let method = RPCMethod<ProjectsCall, StreamedAnswer>(call.method, changesState: call.changesState)
        let opened = try await client.open(method, call)
        return try await StreamedAnswer.readOutcome(Value.self, from: opened.stream)
    }
}
