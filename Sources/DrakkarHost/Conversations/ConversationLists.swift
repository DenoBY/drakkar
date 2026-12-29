import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol ConversationsEngine: ToolProjectEngine {
    var placedAgents: [AgentRecord] { get }
}

extension HostEngine: ConversationsEngine {
    var placedAgents: [AgentRecord] { turns.placedRecords }
}

/// Which sessions a client without the machine's paths may read: those of the machine's projects, of its Scratch and of
/// the agents in its panes.
struct ConversationLists: Sendable {
    let addresses: WorkspaceAddresses
    let sessions: MachineSessions
    let agents: AgentRegistry
    /// Where a server's Scratch works; `nil` on a machine whose window keeps Scratch.
    let scratch: URL?
    let engine: EngineReach<any ConversationsEngine>
    let log: DrakkarLog

    static let most = 200

    private struct Listed {
        var summaries: [SessionSummary]
        var project: ToolProject?
    }

    func list(_ scope: ConversationScope) async throws(HostError) -> [Conversation] {
        let running = try await running()
        guard scope != .running else { return await conversations(of: running) }
        let listed = try await sessions(in: scope)
        return listed.summaries.prefix(Self.most).map { summary in
            let session = AgentSession(agent: summary.agent, id: summary.id)
            let agent = running.first { $0.session == session }
            return Conversation(
                session: session,
                agentID: agent?.agentID,
                title: summary.title,
                lastLine: agent?.lastLine,
                workspace: listed.project.map { ProjectWorkspace($0.workspace(holding: summary.cwd), of: $0) },
                updatedAt: summary.updatedAt
            )
        }
    }

    func transcript(of session: AgentSession, in scope: ConversationScope) async throws(HostError) -> URL {
        if scope == .running {
            guard try await running().contains(where: { $0.session == session }),
                let file = await sessions.transcript(of: session)
            else { throw .notFound }
            return file
        }
        let listed = try await sessions(in: scope).summaries
        guard let found = listed.first(where: { $0.agent == session.agent && $0.id == session.id }) else {
            throw .notFound
        }
        return found.transcript
    }

    func knows(_ agentID: String) async throws(HostError) -> Bool {
        if addresses.places.isPlaced(agentID) { return true }
        return try await running().contains { $0.agentID == agentID }
    }

    func session(ofAgent agentID: String) async -> AgentSession? {
        (try? await running())?.first { $0.agentID == agentID }?.session
    }

    private func running() async throws(HostError) -> [AgentRecord] {
        let records = await Self.records(on: try engine())
        return records.filter { $0.agentID != nil && $0.session != nil }
    }

    private static func records(on engine: some ConversationsEngine) async -> [AgentRecord] {
        await engine.placedAgents
    }

    private func conversations(of running: [AgentRecord]) async -> [Conversation] {
        var conversations: [Conversation] = []
        for record in running {
            guard let session = record.session, let agentID = record.agentID else { continue }
            let found = record.workspace == nil ? nil : try? await addresses.find(.agent(agentID))
            var title = record.title
            if title == nil, let folder = record.workspace?.folder ?? scratch?.path(percentEncoded: false) {
                let directory = URL(filePath: folder, directoryHint: .isDirectory)
                title = await sessions.title(of: session, in: directory)?.text
            }
            conversations.append(
                Conversation(
                    session: session,
                    agentID: agentID,
                    title: title,
                    lastLine: record.lastLine,
                    workspace: found.map { ProjectWorkspace($0.workspace, of: $0.project) },
                    updatedAt: record.statusSince ?? record.at
                )
            )
        }
        return conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func sessions(in scope: ConversationScope) async throws(HostError) -> Listed {
        var listed: Listed
        switch scope {
        case .running:
            return Listed(summaries: [])
        case .project(let id):
            let project = try await addresses.read(id)
            let layout = project.layout
            let copies = SessionScope.copyFolders(
                of: project.root,
                layout: layout,
                workspaces: layout?.workspacesFolders(ofProject: project.root) ?? [],
                agents: agents
            )
            let folders = [project.root] + project.workspaces.map(\.path)
            let scope = SessionScope(directories: folders, workspacesFolders: copies)
            listed = Listed(summaries: await sessions.sessions(in: scope), project: project)
        case .workspace(let address):
            let found = try await addresses.find(address)
            let members = found.workspace.group?.members.map(\.worktree) ?? []
            let scope = SessionScope(directories: [found.workspace.path] + members)
            listed = Listed(summaries: await sessions.sessions(in: scope), project: found.project)
        case .scratch:
            listed = Listed(summaries: await scratchSessions())
        }
        listed.summaries.removeAll(where: \.isHeadless)
        return listed
    }

    private func scratchSessions() async -> [SessionSummary] {
        if let scratch { return await sessions.sessions(in: SessionScope(directories: [scratch])) }
        let kept = addresses.projects.scratchSessions
        guard !kept.isEmpty else { return [] }
        let folders = Array(Set(kept.map(\.folder)))
        let ids = Set(kept.map(\.session))
        return await sessions.sessions(in: SessionScope(directories: folders)).filter {
            ids.contains(AgentSession(agent: $0.agent, id: $0.id))
        }
    }
}

extension AgentRecord {
    fileprivate var session: AgentSession? { agent.map { AgentSession(agent: $0, id: sessionID) } }
}
