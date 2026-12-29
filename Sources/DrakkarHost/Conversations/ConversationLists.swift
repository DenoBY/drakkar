import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol ConversationsEngine: ToolProjectEngine {
    var agentsInPanes: [AgentRecord] { get }
    func sessionOfOpenTab(_ agentID: String) -> AgentSession?
    func sessionRenamed(_ session: AgentSession, to name: String)
}

extension HostEngine: ConversationsEngine {
    var agentsInPanes: [AgentRecord] { turns.agentsInPanes }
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

    struct Kept: Sendable {
        var summary: SessionSummary
        var project: ToolProject?
    }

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
        return try await kept(session, in: scope).summary.transcript
    }

    func kept(_ session: AgentSession, in scope: ConversationScope) async throws(HostError) -> Kept {
        guard AgentStart.resume(sessionID: session.id).namesOnlyUUIDs else { throw .notFound }
        let listed = try await sessions(in: scope)
        guard let found = listed.summaries.first(where: { $0.agent == session.agent && $0.id == session.id }) else {
            throw .notFound
        }
        return Kept(summary: found, project: listed.project)
    }

    func summary(of address: ConversationAddress) async throws(HostError) -> SessionSummary {
        let record: AgentRecord?
        switch address {
        case .session(let session, let scope) where scope != .running:
            return try await kept(session, in: scope).summary
        case .session(let session, _):
            record = try await running().first { $0.session == session }
        case .agent(let agentID):
            record = try await running().first { $0.agentID == agentID }
        }
        guard let record, let session = record.session, AgentStart.resume(sessionID: session.id).namesOnlyUUIDs,
            let file = await sessions.transcript(of: session)
        else { throw .notFound }
        let folder = record.workspace?.folder ?? file.deletingLastPathComponent().path(percentEncoded: false)
        return SessionSummary(
            id: session.id,
            agent: session.agent,
            cwd: URL(filePath: folder, directoryHint: .isDirectory),
            title: record.title ?? "",
            titleSource: .custom,
            branch: nil,
            messageCount: nil,
            startedAt: nil,
            updatedAt: record.at,
            isHeadless: false,
            transcript: file
        )
    }

    func runningAgent(in session: AgentSession) async -> String? {
        try? await running().first { $0.session == session }?.agentID
    }

    func knows(_ agentID: String) -> Bool { addresses.places.isPlaced(agentID) }

    func session(ofAgent agentID: String) async -> AgentSession? {
        guard let engine = try? engine() else { return nil }
        let running = await Self.records(on: engine).first { $0.agentID == agentID }?.session
        if let running { return running }
        return await engine.isolated { $0.sessionOfOpenTab(agentID) }
    }

    func renamed(_ session: AgentSession, to name: String) async {
        await (try? engine())?.isolated { $0.sessionRenamed(session, to: name) }
    }

    private func running() async throws(HostError) -> [AgentRecord] {
        await Self.records(on: try engine()).filter { !($0.status?.isOver ?? false) }
    }

    private static func records(on engine: some ConversationsEngine) async -> [AgentRecord] {
        await engine.agentsInPanes
    }

    private func conversations(of running: [AgentRecord]) async -> [Conversation] {
        var conversations: [Conversation] = []
        var projects: [String: ToolProject] = [:]
        for record in running {
            guard let session = record.session, let agentID = record.agentID else { continue }
            var workspace: ProjectWorkspace?
            if let place = record.workspace {
                if projects[place.project] == nil { projects[place.project] = try? await addresses.read(place) }
                workspace = projects[place.project].map { project in
                    let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
                    return ProjectWorkspace(project.workspace(holding: folder), of: project)
                }
            }
            let folder = record.workspace?.folder ?? scratch?.path(percentEncoded: false) ?? "/"
            let kept = await sessions.title(of: session, in: URL(filePath: folder, directoryHint: .isDirectory))
            conversations.append(
                Conversation(
                    session: session,
                    agentID: agentID,
                    title: kept?.text ?? record.title,
                    lastLine: record.lastLine,
                    workspace: workspace,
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

extension AgentStatus {
    fileprivate var isOver: Bool {
        if case .exited = self { true } else { false }
    }
}
