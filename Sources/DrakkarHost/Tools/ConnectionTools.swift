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
// or deletes waits for the user's Allow, and a machine that keeps only the Mac's copy changes nothing.
// Plain secrets go in the agents' environment as they start.
struct ConnectionTools {
    static var names: Set<String> { AutomationMCPTools.connectionNames }

    /// The tools the agent of a server's Scratch calls the engine for.
    static let scratchNames = AutomationMCPTools.connectionNames

    /// Who calls a connection tool, as the engine and the window know it.
    struct Caller {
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
        var toldPlace: String?

        /// How the yellow block names where it runs.
        var placeName: String {
            if let toldPlace { return toldPlace }
            guard let place else { return AgentChangeAuthor.scratch }
            return place.projectName ?? URL(filePath: place.project, directoryHint: .isDirectory).lastPathComponent
        }
    }

    /// The plain secrets the agents of `target` start with, by variable.
    func environment(for target: ConnectionTarget, on engine: isolated some ConnectionToolsEngine) async -> [String:
        String]
    {
        await engine.connectionsBook?.environment(for: target) ?? [:]
    }

    /// The machine's connections the agents of `target` have, for their instructions: names and kinds only.
    func catalog(for target: ConnectionTarget, on engine: isolated some ConnectionToolsEngine) async
        -> [ConnectionCatalog.Entry]
    {
        guard let rules = try? await rules(for: target, on: engine) else { return [] }
        return rules.snapshot.catalog(for: rules.caller)
    }

    func answer(_ call: AgentToolCall, on engine: isolated some ConnectionToolsEngine) async -> AgentToolAnswer {
        let params = call.params
        let facts = Self.facts(of: params)
        let caller = Caller(
            agentID: params.agentID,
            target: .project(call.place.project),
            place: call.place,
            folder: call.place.folder,
            agent: engine.agentKind(ofPane: params.agentID) ?? call.agent,
            users: facts?.users,
            toldPlace: facts?.place
        )
        return await answer(params, as: caller, on: engine)
    }

    /// Answers a connection tool for an agent of Scratch, which works in `folder`; `nil` for one whose folder the file
    /// tools do not take.
    func answerScratch(
        _ params: AgentToolParams,
        folder: String?,
        agent: AgentKind,
        on engine: isolated some ConnectionToolsEngine
    )
        async -> AgentToolAnswer
    {
        let facts = Self.facts(of: params)
        let caller = Caller(
            agentID: params.agentID,
            target: .scratch,
            folder: folder,
            agent: engine.agentKind(ofPane: params.agentID) ?? agent,
            users: facts?.users,
            toldPlace: facts?.place
        )
        return await answer(params, as: caller, on: engine)
    }

    /// What the window that asks tells of the call, `nil` for the agent's own call to `/mcp`.
    private static func facts(of params: AgentToolParams) -> ConnectionToolFacts? {
        switch params.context {
        case .pane(.connection(let facts)), .scratch(.connection(let facts, _)): facts
        default: nil
        }
    }

    private func answer(_ params: AgentToolParams, as caller: Caller, on engine: isolated some ConnectionToolsEngine)
        async
        -> AgentToolAnswer
    {
        do throws(AutomationToolRefusal) {
            let answer: JSONValue
            switch params.tool {
            case AutomationMCPTools.connectionCall:
                return await call(params.arguments, as: caller, gateway: try book(on: engine).gateway, on: engine)
            case AutomationMCPTools.connectionList:
                answer = try await list(for: caller.target, in: try book(on: engine), on: engine)
            case AutomationMCPTools.connectionSave:
                answer = try await save(params, as: caller, edits: try edits(on: engine), on: engine)
            case AutomationMCPTools.connectionDelete:
                answer = try await delete(params, as: caller, edits: try edits(on: engine), on: engine)
            default:
                throw AutomationToolRefusal(DrakkarMCPTools.noTool(params.tool))
            }
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: answer), isError: false)
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    /// The machine's connections.
    private func book(on engine: isolated some ConnectionToolsEngine) throws(AutomationToolRefusal)
        -> any ConnectionsBook
    {
        guard let book = engine.connectionsBook else {
            throw AutomationToolRefusal("Drakkar keeps no connections on \(engine.machine.name).")
        }
        return book
    }

    /// What changes the machine's connections: none but the user's Mac's, as the Mac's sync would put a server's
    /// change back.
    private func edits(on engine: isolated some ConnectionToolsEngine) throws(AutomationToolRefusal)
        -> any ConnectionsBookEdits
    {
        guard let edits = engine.connectionEdits else { throw AutomationToolRefusal(ConnectionToolRules.onlyOnTheMac) }
        return edits
    }

    /// The rules of the tools for an agent of `target` over the machine's connections as they are now.
    private func rules(for target: ConnectionTarget, on engine: isolated some ConnectionToolsEngine)
        async throws(AutomationToolRefusal) -> ConnectionToolRules
    {
        let snapshot: ConnectionsSnapshot
        do throws(ConnectionsBookError) {
            snapshot = try await engine.connectionsBook?.snapshot() ?? ConnectionsSnapshot()
        } catch {
            throw AutomationToolRefusal(ErrorText.of(error))
        }
        return ConnectionToolRules(snapshot: snapshot, caller: target, folding: engine.foldTitle)
    }

    /// Refuses a change by an agent whose pane retired, or left its place, during the call: checked again after each
    /// await, right before what it changes.
    private func checkStillPlaced(_ caller: Caller, on engine: isolated some ConnectionToolsEngine)
        throws(ConnectionsBookError)
    {
        guard let place = caller.place, engine.toolPlace(of: caller.agentID) != place else { return }
        throw ConnectionsBookError(DrakkarMCPTools.noPane(caller.agentID))
    }

    /// ``checkStillPlaced(_:on:)`` in the words of a tool's refusal.
    private func refuseUnlessStillPlaced(_ caller: Caller, on engine: isolated some ConnectionToolsEngine)
        throws(AutomationToolRefusal)
    {
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller, on: engine)
        } catch {
            throw AutomationToolRefusal(ErrorText.of(error))
        }
    }

    // MARK: - connection_call

    /// Calls a tool of a connection the caller reaches, through the machine's gateway: one bound to its project, any
    /// for Scratch.
    private func call(
        _ arguments: [String: JSONValue],
        as caller: Caller,
        gateway: any ConnectionGateway,
        on engine: isolated some ConnectionToolsEngine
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
            engine.tellConnectionCalls()
            return AgentToolAnswer(text: result.text, isError: result.isError)
        }
    }

    // MARK: - connection_list

    /// Lists what the caller looks after: for an agent of a project what is bound to its project, which it calls or
    /// has in its environment, for Scratch every connection; each MCP server's tools with their arguments, its server
    /// started if need be.
    private func list(
        for target: ConnectionTarget,
        in book: any ConnectionsBook,
        on engine: isolated some ConnectionToolsEngine
    )
        async throws(AutomationToolRefusal) -> JSONValue
    {
        let rules = try await rules(for: target, on: engine)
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
                // swiftlint:disable:next unowned_task - its handle is kept in `reads`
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

    private func save(
        _ params: AgentToolParams,
        as caller: Caller,
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionToolsEngine
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let request = try await rules(for: caller.target, on: engine).saveRequest(params.arguments)
        // Values a rename moves are outside the files' names until it ends.
        await edits.removeLeftValues()
        try refuseUnlessStillPlaced(caller, on: engine)
        var name = request.name
        var renames: [ConnectionRename] = []
        var changed = false
        var asked: AgentRequestNews?
        // Told even when a later part is refused: what was done stays done.
        defer { if changed { engine.tellConnectionsChanged(ConnectionBookChange(renames: renames, asked: asked)) } }
        if let from = request.renamedFrom {
            try await rules(for: caller.target, on: engine).checkRenamable(from)
            do throws(ConnectionsBookError) {
                try checkStillPlaced(caller, on: engine)
                let freeing = engine.freeingDeletedNames()
                renames += try await edits.rename(from, to: name, freeing: freeing)
                changed = true
            } catch {
                throw AutomationToolRefusal(ErrorText.of(error))
            }
        }
        if let proposal = request.proposal {
            asked = try await ask(proposal, of: request, as: caller, edits: edits, on: engine)
            changed = true
        }
        if let folder = request.folder {
            let filed = try await file(name, in: folder, as: caller, edits: edits, on: engine)
            renames += filed
            changed = changed || !filed.isEmpty
            name = filed.first { $0.from == name }?.to ?? name
        }
        if request.isNew { try await bindNew(name, as: caller, edits: edits, on: engine) }
        let rules = try await rules(for: caller.target, on: engine)
        let shown = rules.snapshot.shownRequest(about: name)
        let saved = shown?.proposed ?? rules.snapshot.entry(named: name)?.shown
        var missing: [String] = []
        if let saved, let book = engine.connectionsBook {
            let set = await book.secretsSet(of: [saved])[saved.name] ?? [:]
            missing = saved.secretNames.filter { set[$0] != true }
        }
        var json: [String: JSONValue] = [
            "connection": .string(name),
            "waits_for_allow": .bool(rules.snapshot.waits(name)),
            "secrets_not_set": .array(missing.map(JSONValue.string)),
            "note": .string(
                ConnectionToolRules.savedNote(
                    renamedFrom: request.renamedFrom,
                    change: shown?.request.change,
                    proposed: request.proposal != nil,
                    missing: missing
                )
            ),
        ]
        if let from = request.renamedFrom { json["renamed_from"] = .string(from) }
        if let filed = rules.snapshot.folder(of: name) { json["folder"] = .string(filed) }
        return .object(json)
    }

    private func ask(
        _ proposal: Connection,
        of request: ConnectionToolRules.SaveRequest,
        as caller: Caller,
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionToolsEngine
    ) async throws(AutomationToolRefusal) -> AgentRequestNews? {
        let before = try await rules(for: caller.target, on: engine).snapshot
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller, on: engine)
            // A deleted connection's values must never reach what an agent wrote under its name, even once allowed.
            if before.entry(named: proposal.name) == nil { try await engine.freeingDeletedNames()([proposal.name]) }
            try checkStillPlaced(caller, on: engine)
            let asked = try await edits.ask(proposal, by: author(of: caller, on: engine), asNew: request.isNew)
            return Self.news(of: asked, in: before, from: caller)
        } catch {
            let reason = ErrorText.of(error)
            throw AutomationToolRefusal(request.renamedFrom == nil ? reason : ConnectionToolRules.renamedFirst(reason))
        }
    }

    private static func news(of asked: ConnectionRequest?, in before: ConnectionsSnapshot, from caller: Caller)
        -> AgentRequestNews?
    {
        guard let asked, !before.requests.contains(where: { $0.id == asked.id }) else { return nil }
        return AgentRequestNews(request: asked.id, agentID: caller.agentID)
    }

    /// Files a connection as `connection_save` asked: a folder of that name in any case takes it, else a new one.
    ///
    /// - Returns: The new names.
    private func file(
        _ connection: String,
        in folder: String,
        as caller: Caller,
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionToolsEngine
    ) async throws(AutomationToolRefusal) -> [ConnectionRename] {
        let rules = try await rules(for: caller.target, on: engine)
        let current = rules.snapshot.folder(of: connection)
        let freeing = engine.freeingDeletedNames()
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller, on: engine)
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
        as caller: Caller,
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionToolsEngine
    ) async throws(AutomationToolRefusal) {
        guard let binding = try await rules(for: caller.target, on: engine).bindsNew(name) else { return }
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller, on: engine)
            try await edits.bind(connection: name, to: binding)
        } catch {
            throw AutomationToolRefusal(ConnectionToolRules.notBound(ErrorText.of(error)))
        }
    }

    // MARK: - connection_delete

    private func delete(
        _ params: AgentToolParams,
        as caller: Caller,
        edits: any ConnectionsBookEdits,
        on engine: isolated some ConnectionToolsEngine
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let rules = try await rules(for: caller.target, on: engine)
        let name = try rules.deleted(params.arguments)
        try rules.checkUnused(name, users: caller.users)
        do throws(ConnectionsBookError) {
            try checkStillPlaced(caller, on: engine)
            guard rules.snapshot.isAddedByAgent(name) else {
                let asked = try await edits.askDelete(name, by: author(of: caller, on: engine))
                if let news = Self.news(of: asked, in: rules.snapshot, from: caller) {
                    engine.tellConnectionsChanged(ConnectionBookChange(asked: news))
                }
                return ConnectionToolRules.deletionAsked(name)
            }
            try await engine.deleteConnection(
                name,
                by: author(of: caller, on: engine),
                origin: nil,
                answering: rules.snapshot.shownRequest(about: name),
                stillAsked: { () throws(ConnectionsBookError) in try checkStillPlaced(caller, on: engine) }
            )
        } catch {
            throw AutomationToolRefusal(ErrorText.of(error))
        }
        return ConnectionToolRules.deletedAnswer(name)
    }

    /// The agent of `caller` as the yellow block and the notice of its change name it.
    private func author(of caller: Caller, on engine: isolated some ConnectionToolsEngine) -> AgentChangeAuthor {
        AgentChangeAuthor(
            agent: caller.agent,
            place: caller.placeName,
            savedAt: engine.automationsNow()
        )
    }
}
