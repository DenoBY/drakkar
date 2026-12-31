import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct AgentBeginnings: Sendable {
    typealias Place = WorkspaceToolApply.BeginAgent.Place

    struct Plan: Sendable {
        var place: Place
        var project: ToolProject?
        var projectID: ProjectID?
        var agent: AgentKind?
        var model: String?
        var text: String?
        var device: HostEngine.DeviceID?

        var hearsTextOnlyOnceItRuns: Bool {
            switch place {
            case .session, .inboxItem: true
            case .newWorkspace, .folder, .scratch: false
            }
        }
    }

    enum Stop: Error {
        case host(HostError)
        case refused(AgentBeginRefusal)
    }

    let lists: ConversationLists
    let places: AgentPlaces
    let machine: AutomationToolMachine
    let files: PastedFiles?
    let engine: EngineReach<any BeginningsEngine>
    private let conversations = TurnGates<AgentBeginning>()
    private let starts = CallsUnderWay<HostEngine.Peer>()

    private var addresses: WorkspaceAddresses { lists.addresses }

    func begin(_ params: AgentBeginParams, from peer: HostEngine.Peer) async throws(HostError)
        -> AgentBeginAnswer
    {
        guard let conversation = Self.conversation(of: params.what) else {
            return try await beginNow(params, from: peer)
        }
        return try await conversations.run(conversation) { () async throws(HostError) in
            try await beginNow(params, from: peer)
        }
    }

    /// Two agents on one session would write its transcript twice, whichever list or device it was named from.
    private static func conversation(of what: AgentBeginning) -> AgentBeginning? {
        switch what {
        case .session(let session, _): .session(session, in: .running)
        case .inboxItem: what
        case .newWorkspace, .backlogTask, .chat, .scratch: nil
        }
    }

    private func beginNow(_ params: AgentBeginParams, from peer: HostEngine.Peer) async throws(HostError)
        -> AgentBeginAnswer
    {
        let device = peer.device
        let start = try starts.begin(of: peer, atMost: peer.mostBeginnings)
        defer { start.end() }
        do throws(Stop) {
            try await requirePaired(device)
            let params = try naming(params)
            if let running = await agentAlready(in: params.what) {
                start.end()
                return .begun(try await goOn(running, with: params.text, from: device))
            }
            var plan = try await plan(params)
            plan.device = device
            plan.agent = try await agent(for: plan)
            // Re-check after await: the device may have been removed meanwhile.
            try await requirePaired(device)
            let begun = try await begin(plan)
            start.end()
            return .begun(await handingText(of: plan, to: begun))
        } catch {
            switch error {
            case .host(let error): throw error
            case .refused(let refusal): return .refused(refusal)
            }
        }
    }

    // MARK: - Files

    func keep(
        _ params: AgentFileParams,
        from device: HostEngine.DeviceID?,
        reading upload: () async throws -> [UInt8]
    ) async throws -> AgentFileAnswer {
        guard let files else { throw HostError.refused(.notOnThisMachine) }
        let bytes = try await upload()
        guard let engine = try? engine(), await !engine.isolated({ $0.isRemoved(device) }) else {
            throw HostError.cancelled
        }
        do {
            return AgentFileAnswer(id: try files.keepFirst(bytes, named: params.name))
        } catch let refusal as HostError {
            throw refusal
        } catch {
            DrakkarLog(.agents).error("A file for an agent to start with cannot be kept", error: error)
            throw HostError.internal
        }
    }

    private func naming(_ params: AgentBeginParams) throws(Stop) -> AgentBeginParams {
        guard let ids = params.files, !ids.isEmpty else { return params }
        guard ids.count <= DeviceRights.mostFirstFiles else {
            let most = "An agent starts with up to \(DeviceRights.mostFirstFiles) files."
            throw .refused(AgentBeginRefusal(.notStarted, most))
        }
        let paths = ids.compactMap { files?.pathOfFirst($0) }
        guard paths.count == ids.count else {
            throw .refused(AgentBeginRefusal(.fileGone, "A file of this message is no longer there. Attach it again."))
        }
        var params = params
        if case .newWorkspace = params.what, params.name == nil {
            let isWritten = params.text?.trimming(.whitespacesAndNewlines).isEmpty == false
            params.name = isWritten ? params.text : paths[0].split(separator: "/").last.map(String.init)
        }
        params.text = FirstFiles.text(params.text, naming: paths)
        return params
    }

    private func requirePaired(_ device: HostEngine.DeviceID?) async throws(Stop) {
        guard let engine = try? engine() else { throw .host(.cancelled) }
        guard await !engine.isolated({ $0.isRemoved(device) }) else { throw .host(.cancelled) }
    }

    private func agentAlready(in what: AgentBeginning) async -> String? {
        switch what {
        case .session(let session, _): await lists.runningAgent(in: session)
        case .inboxItem(let id): await runningAgent(ofItem: id)
        case .newWorkspace, .backlogTask, .chat, .scratch: nil
        }
    }

    private func runningAgent(ofItem id: UUID) async -> String? {
        guard let engine = try? engine() else { return nil }
        let placed = places.agents(ofInboxItem: id)
        return await engine.isolated { engine in placed.first { engine.runsAgent($0) } }
    }

    private func goOn(_ agentID: String, with text: String?, from device: HostEngine.DeviceID?) async throws(Stop)
        -> BegunAgent
    {
        var isTaken = true
        if let text { isTaken = await say(text, to: agentID, from: device, isStarting: false) }
        return BegunAgent(agentID: agentID, workspace: .agent(agentID), isTextTaken: isTaken)
    }

    private func say(_ text: String, to agentID: String, from device: HostEngine.DeviceID?, isStarting: Bool) async
        -> Bool
    {
        guard let engine = try? engine() else { return false }
        return (try? await engine.say(text, to: agentID, from: device, isStarting: isStarting)) ?? false
    }

    private func plan(_ params: AgentBeginParams) async throws(Stop) -> Plan {
        if let model = params.model, !AgentModelName.isUsable(model) {
            throw .refused(AgentBeginRefusal(.notStarted, "This model's name can't be used."))
        }
        let text = params.text.map(BracketedPaste.withoutKeys).flatMap {
            $0.trimming(.whitespacesAndNewlines).isEmpty ? nil : $0
        }
        var plan = Plan(place: .scratch, agent: params.agent, model: params.model, text: text)
        switch params.what {
        case .newWorkspace(let id):
            guard let text else {
                throw .refused(AgentBeginRefusal(.nothingToDo, "Write what the agent should do."))
            }
            let project = try await openProject(id)
            (plan.project, plan.projectID) = (project, id)
            plan.place = .newWorkspace(project: project.root, name: params.name ?? text, backlogTask: nil)
        case .backlogTask(let id, let number):
            let project = try await openProject(id)
            let task = try await task(number, of: project)
            (plan.project, plan.projectID) = (project, id)
            let whole = [Self.prompt(of: task), text].compactMap(\.self).joined(separator: "\n\n")
            guard whole.utf8.count <= DeviceRights.longestText else {
                throw .refused(AgentBeginRefusal(.notStarted, "This task is too long to hand to an agent."))
            }
            plan.text = BracketedPaste.withoutKeys(whole)
            plan.place = .newWorkspace(project: project.root, name: params.name ?? task.title, backlogTask: number)
        case .chat(let address):
            let found = try await find(address)
            (plan.project, plan.projectID) = (found.project, try await openProject(at: found.project.root))
            plan.place = .folder(found.workspace.path, project: found.project.root)
        case .scratch:
            break
        case .session(let session, let scope):
            let kept = try await kept(session, in: scope)
            if let project = kept.project {
                (plan.project, plan.projectID) = (project, try await openProject(at: project.root))
            }
            plan.agent = session.agent
            plan.place = .session(kept.summary, project: kept.project?.root)
        case .inboxItem(let id):
            plan.place = .inboxItem(id)
        }
        return plan
    }

    private static func prompt(of task: BacklogTask) -> String {
        ["Do task #\(task.number) of the backlog: \(task.title)", task.body]
            .filter { !$0.trimming(.whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
    }

    private func find(_ address: WorkspaceAddress) async throws(Stop) -> WorkspaceAddresses.Found {
        if case .agentWorktree = address { throw .host(.notFound) }
        do throws(HostError) { return try await addresses.find(address) } catch { throw .host(error) }
    }

    private func kept(_ session: AgentSession, in scope: ConversationScope) async throws(Stop)
        -> ConversationLists.Kept
    {
        do throws(HostError) { return try await lists.kept(session, in: scope) } catch { throw .host(error) }
    }

    private func openProject(_ id: ProjectID) async throws(Stop) -> ToolProject {
        let entry: WindowProjects.Entry
        do throws(HostError) { entry = try await addresses.projects.project(id) } catch { throw .host(error) }
        if let refusal = refusal(of: entry) { throw .refused(refusal) }
        do throws(HostError) { return try await addresses.read(id) } catch { throw .host(error) }
    }

    private func openProject(at root: URL) async throws(Stop) -> ProjectID {
        guard let entry = await addresses.projects.project(at: root) else { throw .host(.notFound) }
        if let refusal = refusal(of: entry) { throw .refused(refusal) }
        return entry.id
    }

    private func refusal(of project: WindowProjects.Entry) -> AgentBeginRefusal? {
        switch EngineProjects.obstacle(of: project) {
        case .folderMissing:
            AgentBeginRefusal(
                .folderMissing,
                "The folder of \(project.name) isn't there. If it's on a disk, connect it."
            )
        case .closedOnMac:
            .projectClosed(project.name)
        default: nil
        }
    }

    private func task(_ number: Int, of project: ToolProject) async throws(Stop) -> BacklogTask {
        guard let engine = try? engine() else { throw .host(.cancelled) }
        guard let task = await engine.backlogTask(number, of: project.root) else { throw .host(.notFound) }
        let listed = Set(project.workspaces.map(\.key))
        guard !task.isHeld(listed: listed.contains) else {
            throw .refused(AgentBeginRefusal(.taskTaken, "An agent already works on this task."))
        }
        return task
    }

    private func agent(for plan: Plan) async throws(Stop) -> AgentKind? {
        if case .inboxItem = plan.place { return plan.agent }
        let ready = await addresses.projects.startableAgents()
        if let agent = plan.agent {
            guard ready.contains(agent) else {
                throw .refused(.notReady(agent, on: machine))
            }
            return agent
        }
        guard let first = ready.first else {
            throw .refused(AgentBeginRefusal(.agentNotReady, "No agent is set up on \(machine.name)."))
        }
        return machine == .server ? first : nil
    }

    private func begin(_ plan: Plan) async throws(Stop) -> BegunAgent {
        guard let engine = try? engine() else { throw .host(.cancelled) }
        let begun =
            switch machine {
            case .server: try await engine.beginHere(plan)
            case .mac: try await engine.beginInWindow(plan)
            }
        return BegunAgent(
            agentID: begun.agentID,
            workspace: await address(of: begun, plan),
            name: begun.name,
            waitsForSetup: begun.waitsForSetup
        )
    }

    private func handingText(of plan: Plan, to begun: BegunAgent) async -> BegunAgent {
        guard plan.hearsTextOnlyOnceItRuns, let text = plan.text else { return begun }
        var answer = begun
        answer.isTextTaken = false
        if let agentID = begun.agentID {
            answer.isTextTaken = await say(text, to: agentID, from: plan.device, isStarting: true)
        }
        return answer
    }

    private func address(of begun: WorkspaceToolApplied.BegunInWindow, _ plan: Plan) async -> WorkspaceAddress? {
        guard let folder = begun.folder, let project = plan.project, let id = plan.projectID,
            let engine = try? engine()
        else { return nil }
        if PathKey.normalized(folder) == project.key { return .main(project: id) }
        if let group = begun.groupID { return .workspace(project: id, id: group) }
        if let known = project.workspace(holding: folder).id { return .workspace(project: id, id: known) }
        if let made = await engine.workspaceID(at: folder) { return .workspace(project: id, id: made) }
        return begun.agentID.map(WorkspaceAddress.agent)
    }
}

extension HostEngine.Peer {
    var mostOpenBeginnings: Int { device == nil ? .max : DeviceRights.mostOpenBeginnings }
}
