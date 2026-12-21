import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The connection tools, the one answer of every machine to its agents (`ConnectionToolRules`): through `/mcp` on a
// server, and through `agent.tool` for this Mac's window, which tells what only it knows (`ConnectionToolFacts`). An
// agent of a project reaches what is bound to its project, the agent of Scratch every connection; what an agent saves
// waits for the user's Allow, and a machine that keeps only the Mac's copy changes nothing. Plain secrets go in the
// agents' environment as they start.
extension HostEngine {
    /// The tools the agent of a server's Scratch calls the engine for.
    static let scratchToolNames = AutomationMCPTools.connectionNames

    /// Who calls a connection tool, as the engine and the window know it.
    struct ConnectionToolCaller {
        /// The pane of the agent.
        var agentID: String
        /// Its project, by its root here, or Scratch.
        var target: ConnectionTarget
        /// Where the engine placed its pane, `nil` in Scratch: a pane retired meanwhile changes nothing.
        var place: AgentWorkspace?
        /// The folder of its task, where an SSH connection's file tools copy to and from; `nil` for none.
        var folder: String?
        /// The agent, which the yellow block of what it saves names.
        var agent: AgentKind
        /// The automations that use the connection the call names, `nil` when no one told them.
        var users: [ConnectionUser]?

        /// How the yellow block names where it runs.
        var placeName: String {
            guard let place else { return AgentChangeAuthor.scratch }
            return place.projectName ?? URL(filePath: place.project, directoryHint: .isDirectory).lastPathComponent
        }
    }

    /// The plain secrets the agents of `target` start with, by variable.
    func connectionEnvironment(for target: ConnectionTarget) async -> [String: String] {
        await connections?.environment(for: target) ?? [:]
    }

    /// The machine's connections the agents of `target` have, for their instructions: names and kinds only.
    func connectionCatalog(for target: ConnectionTarget) async -> [ConnectionCatalog.Entry] {
        guard let rules = try? await connectionRules(for: target) else { return [] }
        return rules.snapshot.catalog(for: rules.caller)
    }

    /// Answers a connection tool for the agent working at `place`.
    func answerConnectionTool(_ params: AgentToolParams, at place: AgentWorkspace, agent: AgentKind) async
        -> AgentToolAnswer
    {
        let caller = ConnectionToolCaller(
            agentID: params.agentID,
            target: .project(place.project),
            place: place,
            folder: place.folder,
            agent: turns[params.agentID]?.kind ?? agent,
            users: Self.connectionFacts(of: params)?.users
        )
        return await answerConnectionTool(params, as: caller)
    }

    /// Answers a connection tool for an agent of Scratch, which works in `folder`; `nil` for one whose folder the file
    /// tools do not take.
    func answerScratchConnectionTool(_ params: AgentToolParams, folder: String?, agent: AgentKind) async
        -> AgentToolAnswer
    {
        let caller = ConnectionToolCaller(
            agentID: params.agentID,
            target: .scratch,
            folder: folder,
            agent: turns[params.agentID]?.kind ?? agent,
            users: Self.connectionFacts(of: params)?.users
        )
        return await answerConnectionTool(params, as: caller)
    }

    /// What the window that asks tells of the call, `nil` for the agent's own call to `/mcp`.
    private static func connectionFacts(of params: AgentToolParams) -> ConnectionToolFacts? {
        switch params.context {
        case .pane(.connection(let facts)), .scratch(.connection(let facts, _)): facts
        default: nil
        }
    }

    private func answerConnectionTool(_ params: AgentToolParams, as caller: ConnectionToolCaller) async
        -> AgentToolAnswer
    {
        do throws(AutomationToolRefusal) {
            let answer: JSONValue
            switch params.tool {
            case AutomationMCPTools.connectionCall:
                return await callConnection(params.arguments, as: caller, gateway: try book().gateway)
            case AutomationMCPTools.connectionList:
                answer = try await listConnections(for: caller.target, in: try book())
            case AutomationMCPTools.connectionSave:
                answer = try await saveConnection(params, as: caller, edits: try edits())
            case AutomationMCPTools.connectionDelete:
                _ = try edits()
                answer = try await deleteConnection(params, as: caller)
            default:
                throw AutomationToolRefusal(DrakkarMCPTools.noTool(params.tool))
            }
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: answer), isError: false)
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    /// The machine's connections.
    private func book() throws(AutomationToolRefusal) -> any ConnectionsBook {
        guard let connections else {
            throw AutomationToolRefusal("Drakkar keeps no connections on \(role.machine.name).")
        }
        return connections
    }

    /// What changes the machine's connections: none but the user's Mac's, as the Mac's sync would put a server's
    /// change back.
    private func edits() throws(AutomationToolRefusal) -> any ConnectionsBookEdits {
        guard let connectionEdits else { throw AutomationToolRefusal(ConnectionToolRules.onlyOnTheMac) }
        return connectionEdits
    }

    /// The rules of the tools for an agent of `target` over the machine's connections as they are now.
    private func connectionRules(for target: ConnectionTarget) async throws(AutomationToolRefusal)
        -> ConnectionToolRules
    {
        let snapshot: ConnectionsSnapshot
        do throws(ConnectionsBookError) {
            snapshot = try await connections?.snapshot() ?? ConnectionsSnapshot()
        } catch {
            throw AutomationToolRefusal(ErrorText.of(error))
        }
        return ConnectionToolRules(snapshot: snapshot, caller: target, folding: flowFold)
    }

    /// Refuses a change by an agent whose pane retired, or left its place, during the call: checked again after each
    /// await, right before what it changes.
    private func checkStillPlaced(_ caller: ConnectionToolCaller) throws(ConnectionsBookError) {
        guard let place = caller.place, toolPlace(of: caller.agentID) != place else { return }
        throw ConnectionsBookError(Self.unknownPane(caller.agentID))
    }

    /// ``checkStillPlaced(_:)`` in the words of a tool's refusal.
    private func refuseUnlessStillPlaced(_ caller: ConnectionToolCaller) throws(AutomationToolRefusal) {
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller)
        } catch {
            throw AutomationToolRefusal(ErrorText.of(error))
        }
    }

    // MARK: - connection_call

    /// Calls a tool of a connection the caller reaches, through the machine's gateway: one bound to its project, any
    /// for Scratch.
    private func callConnection(
        _ arguments: [String: JSONValue],
        as caller: ConnectionToolCaller,
        gateway: any ConnectionGateway
    ) async -> AgentToolAnswer {
        switch ConnectionCallTool.request(from: arguments) {
        case .failure(let refusal):
            return AgentToolAnswer(text: ErrorText.of(refusal), isError: true)
        case .success(let request):
            let result = await gateway.call(
                request.connection,
                tool: request.tool,
                arguments: request.arguments,
                for: .agent(caller.target, folder: caller.folder, kind: caller.agent)
            )
            // The clients hear of it now, not after the journal's watch: a machine may have none.
            tellConnectionCalls()
            return AgentToolAnswer(text: result.text, isError: result.isError)
        }
    }

    // MARK: - connection_list

    /// Lists what the caller looks after: for an agent of a project what is bound to its project, which it calls or
    /// has in its environment, for Scratch every connection; each MCP server's tools with their arguments, its server
    /// started if need be.
    private func listConnections(for target: ConnectionTarget, in book: any ConnectionsBook)
        async
        throws(AutomationToolRefusal) -> JSONValue
    {
        let rules = try await connectionRules(for: target)
        let listed = rules.listed
        let tools = await Self.tools(of: ConnectionToolRules.withTools(listed), gateway: book.gateway)
        let secrets = await book.secretsSet(of: listed.compactMap(\.shown))
        let items = listed.map { entry in
            rules.json(of: entry, secretsSet: secrets[entry.name] ?? [:], tools: tools[entry.name])
        }
        return ["connections": .array(items)]
    }

    /// The tools of the connections `names`, read at once, each against the same limit, or why they can't be.
    private static func tools(of names: [String], gateway: any ConnectionGateway) async
        -> [String: Result<[MCPTool], ConnectionCallRefusal>]
    {
        guard !names.isEmpty else { return [:] }
        let reads = names.map { name in
            (
                name,
                Task {
                    await TimeLimit.run(within: ConnectionToolRules.listWait) {
                        () async -> Result<[MCPTool], ConnectionCallRefusal> in
                        do throws(ConnectionCallRefusal) {
                            return .success(try await gateway.listedTools(of: name))
                        } catch {
                            return .failure(error)
                        }
                    }
                }
            )
        }
        return await withTaskCancellationHandler {
            var tools: [String: Result<[MCPTool], ConnectionCallRefusal>] = [:]
            for (name, read) in reads { tools[name] = await read.value ?? .failure(ConnectionToolRules.late) }
            return tools
        } onCancel: {
            for (_, read) in reads { read.cancel() }
        }
    }

    // MARK: - connection_save

    private func saveConnection(
        _ params: AgentToolParams,
        as caller: ConnectionToolCaller,
        edits: any ConnectionsBookEdits
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let request = try await connectionRules(for: caller.target).saveRequest(params.arguments)
        // Values a rename moves are outside the files' names until it ends.
        await edits.removeLeftValues()
        try refuseUnlessStillPlaced(caller)
        var name = request.name
        var renames: [ConnectionRename] = []
        var changed = false
        // Told even when a later part is refused: what was done stays done.
        defer { if changed { tellConnectionsChanged(renames: renames, origin: nil) } }
        if let from = request.renamedFrom {
            try await connectionRules(for: caller.target).checkRenamable(from)
            do throws(ConnectionsBookError) {
                try checkStillPlaced(caller)
                renames += try await edits.rename(from, to: name, freeing: freeingDeletedNames)
                changed = true
            } catch {
                throw AutomationToolRefusal(ErrorText.of(error))
            }
        }
        let waits: Bool
        if let proposal = request.proposal {
            waits = try await propose(proposal, of: request, as: caller, edits: edits)
            changed = true
        } else {
            waits = try await connectionRules(for: caller.target).snapshot.entry(named: name)?.change != nil
        }
        if let folder = request.folder {
            let filed = try await file(name, in: folder, as: caller, edits: edits)
            renames += filed
            changed = changed || !filed.isEmpty
            name = filed.first { $0.from == name }?.to ?? name
        }
        if request.isNew { try await bindNew(name, as: caller, edits: edits) }
        let rules = try await connectionRules(for: caller.target)
        let saved = request.proposal ?? rules.snapshot.entry(named: name)?.shown
        var missing: [String] = []
        if let saved, let book = connections {
            let set = await book.secretsSet(of: [saved])[saved.name] ?? [:]
            missing = saved.secretNames.filter { set[$0] != true }
        }
        var json: [String: JSONValue] = [
            "connection": .string(name),
            "waits_for_allow": .bool(waits),
            "secrets_not_set": .array(missing.map(JSONValue.string)),
            "note": .string(
                ConnectionToolRules.savedNote(
                    renamedFrom: request.renamedFrom,
                    waits: waits,
                    proposed: request.proposal != nil,
                    missing: missing
                )
            ),
        ]
        if let from = request.renamedFrom { json["renamed_from"] = .string(from) }
        if let filed = rules.snapshot.folder(of: name) { json["folder"] = .string(filed) }
        return .object(json)
    }

    /// Saves what the agent proposes, after a rename it asked for.
    ///
    /// - Returns: Whether it waits for the user's Allow.
    private func propose(
        _ proposal: Connection,
        of request: ConnectionToolRules.SaveRequest,
        as caller: ConnectionToolCaller,
        edits: any ConnectionsBookEdits
    ) async throws(AutomationToolRefusal) -> Bool {
        let isNamed = try await connectionRules(for: caller.target).snapshot.entry(named: proposal.name) != nil
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller)
            // A deleted connection's values must never reach what an agent wrote under its name, even once allowed.
            if !isNamed { try await freeingDeletedNames([proposal.name]) }
            try checkStillPlaced(caller)
            return try await edits.propose(proposal, by: author(of: caller), asNew: request.isNew)?.change != nil
        } catch {
            let reason = ErrorText.of(error)
            throw AutomationToolRefusal(request.renamedFrom == nil ? reason : ConnectionToolRules.renamedFirst(reason))
        }
    }

    /// Files a connection as `connection_save` asked: a folder of that name in any case takes it, else a new one.
    ///
    /// - Returns: The new names.
    private func file(
        _ connection: String,
        in folder: String,
        as caller: ConnectionToolCaller,
        edits: any ConnectionsBookEdits
    ) async throws(AutomationToolRefusal) -> [ConnectionRename] {
        let rules = try await connectionRules(for: caller.target)
        let current = rules.snapshot.folder(of: connection)
        let freeing = freeingDeletedNames
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller)
            if folder.isEmpty {
                return current == nil ? [] : try await edits.move(connection, toFolder: nil, freeing: freeing)
            } else if let existing = rules.existingFolder(folder) {
                return existing == current ? [] : try await edits.move(connection, toFolder: existing, freeing: freeing)
            } else {
                return try await edits.addFolder(folder, moving: connection, freeing: freeing)
            }
        } catch {
            throw AutomationToolRefusal(ConnectionToolRules.notFiled(ErrorText.of(error)))
        }
    }

    /// Binds the connection `name` an agent of a project added to that project, unless its folder gives it to it.
    ///
    /// Drakkar binds it as the user would: the binding is no part of the file the agent writes, which gives no access.
    private func bindNew(
        _ name: String,
        as caller: ConnectionToolCaller,
        edits: any ConnectionsBookEdits
    ) async throws(AutomationToolRefusal) {
        guard let binding = try await connectionRules(for: caller.target).bindsNew(name) else { return }
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller)
            try await edits.bind(connection: name, to: binding)
        } catch {
            throw AutomationToolRefusal(ConnectionToolRules.notBound(ErrorText.of(error)))
        }
    }

    // MARK: - connection_delete

    /// Deletes a connection nothing uses: the agent's word alone may not stop the user's automations.
    private func deleteConnection(
        _ params: AgentToolParams,
        as caller: ConnectionToolCaller
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let rules = try await connectionRules(for: caller.target)
        let name = try rules.deleted(params.arguments)
        try rules.checkUnused(name, users: caller.users)
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller)
            try await deleteConnection(name, by: author(of: caller), origin: nil) { () throws(ConnectionsBookError) in
                try self.checkStillPlaced(caller)
            }
        } catch {
            throw AutomationToolRefusal(ErrorText.of(error))
        }
        return ConnectionToolRules.deletedAnswer(name)
    }

    /// The agent of `caller` as the yellow block and the notice of its change name it.
    private func author(of caller: ConnectionToolCaller) -> AgentChangeAuthor {
        AgentChangeAuthor(agent: caller.agent, place: caller.placeName, savedAt: automationParts?.now() ?? Date())
    }
}
