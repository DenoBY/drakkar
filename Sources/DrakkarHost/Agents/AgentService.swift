import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A fact about the turn of a pane's agent that a client told, on its way into the engine's order of hooks.
struct ToldTurnFact: Sendable {
    var told: AgentTurnParams
    /// The agent of a launch, whose own timings its waits take.
    var agent: AgentKind?
    var endsWhenIdle = false
    /// The connection of the client that told it, which does not take it back.
    var origin: String
    /// Called once the fact is queued after every hook queued before it.
    var queued: @Sendable () -> Void
}

/// What a client told of the workspaces its agents created, or of where their panes are, for the engine's count of
/// the workspaces that hold their agent (``WorkspaceWork``).
struct ToldWork: Sendable {
    enum Change: Sendable {
        /// The setup of the workspace at a folder, `nil` once it is over.
        case setup(workspace: String, ChildSetupState?)
        /// A pane was placed in another workspace.
        case placed
    }

    var change: Change
    /// Called once the engine queued it after the hooks read before it.
    var queued: @Sendable () -> Void
}

/// The `agent.*` group: the agents a client starts in terminals of the host's machine, the workspace of each agent
/// pane (``AgentPlaces``), what the client learns of their turns, and the tools of Drakkar a client asks the engine to
/// list (`agent.toolList`) and answer (`agent.tool`) for its agents.
struct AgentService: CallService {
    let terminals: any HostTerminals
    let places: AgentPlaces
    /// Told the pane of each `agent.forget`, whose agent no longer keeps the machine awake.
    let forgotten: AsyncStream<String>.Continuation
    /// Told each fact about the turn of a pane's agent: its start, and what the client tells with `agent.turn`.
    let turns: AsyncStream<ToldTurnFact>.Continuation
    let work: AsyncStream<ToldWork>.Continuation
    /// Reaches the engine, which answers the agents' tools.
    let engine: EngineReach<any AgentServiceEngine>
    let beginnings: AgentBeginnings
    private let begun = CallsUnderWay<HostEngine.Peer>()
    private let said = CallsUnderWay<HostEngine.Peer>()
    private let files = CallsUnderWay<HostEngine.Peer>()
    private let reads = CallsUnderWay<HostEngine.Peer>()

    var group: String { "agent" }

    func answer(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.agentStart.name:
            let params = try call.params(AgentStartParams.self)
            // Placed and started before the program runs: its first hook comes after both.
            if let placement = params.placement {
                places.place(placement)
                await (try engine())
                    .followLiveSource(at: params.liveSourceAddress, ofPane: placement.agentID, kind: params.agent)
                let launched = AgentTurnFact.launched(withPrompt: params.withPrompt ?? false, session: params.sessionID)
                await queue(
                    AgentTurnParams(agentID: placement.agentID, fact: launched),
                    of: params.agent,
                    endsWhenIdle: params.endsWhenIdle ?? false,
                    call
                )
            }
            let opened = try await terminals.open(params.terminal)
            if let placement = params.placement {
                (try engine()).queueTerminal(opened, ofAgent: placement.agentID)
            }
            return .value(opened)
        case RPCMethod.agentRun.name:
            let params = try call.params(AgentRunParams.self)
            try Self.check(params)
            let launch = try await (try engine()).agentTerminal(for: params)
            let placement = params.placement
            places.place(placement)
            await (try engine())
                .followLiveSource(at: launch.liveSourceAddress, ofPane: placement.agentID, kind: params.agent)
            let launched = AgentTurnFact.launched(
                withPrompt: params.session.prompt != nil,
                session: params.session.runningSession
            )
            await queue(
                AgentTurnParams(agentID: placement.agentID, fact: launched),
                of: params.agent,
                endsWhenIdle: launch.endsWhenIdle,
                call
            )
            let opened = try await terminals.open(launch.terminal)
            (try engine()).queueTerminal(opened, ofAgent: placement.agentID)
            return .value(opened)
        case RPCMethod.agentPlace.name:
            let placement = try call.params(AgentPlacement.self)
            places.place(placement)
            await (try engine()).followLiveSource(leftInPane: placement.agentID)
            await queue(.placed)
            return .value(Empty())
        case RPCMethod.agentChildSetup.name:
            let params = try call.params(AgentChildSetupParams.self)
            await queue(.setup(workspace: params.workspace, params.setup))
            return .value(Empty())
        case RPCMethod.agentForget.name:
            let agentID = try call.params(AgentForgetParams.self).agentID
            places.forget(agentID)
            forgotten.yield(agentID)
            return .value(Empty())
        case RPCMethod.agentTurn.name:
            await queue(try call.params(AgentTurnParams.self), of: nil, call)
            return .value(Empty())
        default:
            return try await answerByEngine(call)
        }
    }

    private static func check(_ params: AgentRunParams) throws {
        // Words of the client that go into the agent's argv and a path: session ids only as UUIDs, folders only as
        // absolute paths, never one an option could be read from.
        guard params.session.namesOnlyUUIDs else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "a session id is no UUID")
        }
        let folders = [params.cwd] + (params.placement.workspace?.addedFolders ?? [])
        guard folders.allSatisfy({ $0.hasPrefix("/") }) else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "a folder is no absolute path")
        }
        // A clean start allows Drakkar's tools without asking, and a session of an automation has its own: only
        // for a pane outside every project.
        if params.profile?.isOutsideProjects == true, params.placement.workspace != nil {
            throw RPCErrorObject(
                code: RPCErrorObject.invalidParams,
                message: "a clean start is placed in no workspace"
            )
        }
    }

    /// Answers a call the engine answers itself: an agent's tool or its list, the Mac's settings its agents' tools go by, a save of
    /// an agent's settings the Mac made.
    private func answerByEngine(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.agentTool.name:
            let params = try call.params(AgentToolParams.self)
            return .streamed(await (try engine()).answerClientTool(params, origin: call.origin))
        case RPCMethod.agentToolList.name:
            let params = try call.params(AgentToolListParams.self)
            return .streamed(await (try engine()).toolList(params))
        case RPCMethod.agentSettings.name:
            await (try engine()).keepMacSettings(try call.params(MacAgentSettings.self))
            return .value(Empty())
        case RPCMethod.agentSettingsSaved.name:
            await (try engine()).settingsSaved(try call.params(AgentSettingsSaved.self), by: call.origin)
            return .value(Empty())
        case RPCMethod.agentModels.name:
            let agent = try call.params(AgentModelsParams.self).agent
            return .value(AgentModelsAnswer(await (try engine()).adapters[agent]?.modelsToldByProgram()))
        case RPCMethod.agentView.name:
            (try engine()).queueView(try call.params(AgentViewParams.self), from: call.origin)
            return .value(Empty())
        case RPCMethod.agentIdleEnd.name:
            let agentID = try call.params(AgentIdleEndParams.self).agentID
            return .value(AgentIdleEndAnswer(isIdleEnd: await (try engine()).hasEndedIdle(agentID)))
        case RPCMethod.agentSetupStop.name:
            await (try engine()).stopSetup(at: try call.params(AgentSetupStopParams.self).workspace)
            return .value(Empty())
        default:
            return try await answerAction(call)
        }
    }

    private func answerAction(_ call: HostCall) async throws -> CallReply {
        switch call.method {
        case RPCMethod.agentHand.name:
            let params = try call.params(AgentHandParams.self)
            return .value(AgentHandAnswer(isTaken: await (try engine()).hand(params.text, to: params.agentID)))
        case RPCMethod.agentSay.name:
            let params = try call.params(AgentSayParams.self)
            try Self.check([params.text], from: call.peer)
            let place = try said.begin(of: call.peer, atMost: call.peer.mostMessages)
            defer { place.end() }
            let isTaken = try await (try engine()).say(
                params.text,
                to: params.agentID,
                from: call.peer.device,
                isStarting: false
            )
            return .value(AgentHandAnswer(isTaken: isTaken))
        case RPCMethod.agentBegin.name:
            let params = try call.params(AgentBeginParams.self)
            try Self.check([params.text, params.name, params.model].compactMap(\.self), from: call.peer)
            let place = try begun.begin(of: call.peer, atMost: call.peer.mostOpenBeginnings)
            defer { place.end() }
            return .value(try await beginnings.begin(params, from: call.peer))
        case RPCMethod.agentFileUpload.name, RPCMethod.agentFileRead.name:
            return try await answerAboutFile(call)
        case RPCMethod.agentApplied.name:
            await (try engine()).windowAnswered(try call.params(WindowAnswer.self), by: call.origin)
            return .value(Empty())
        case RPCMethod.agentQueueSend.name:
            let agentID = try call.params(AgentQueueSendParams.self).agentID
            let place = try said.begin(of: call.peer, atMost: call.peer.mostMessages)
            defer { place.end() }
            let isSent = try await (try engine()).sendNow(toAgent: agentID, from: call.peer.device)
            return .value(AgentQueueSendAnswer(isSent: isSent))
        case RPCMethod.agentInterrupt.name:
            let params = try call.params(AgentInterruptParams.self)
            let interruption = AgentInterruption(sendsQueue: params.sendsQueue, connection: call.connection)
            let wasWorking = try await (try engine()).interrupt(params.agentID, interruption)
            return .value(AgentInterruptAnswer(wasWorking: wasWorking))
        case RPCMethod.agentClose.name:
            let params = try call.params(AgentCloseParams.self)
            try await (try engine()).close(params.agentID, stopsWork: params.stopsWork)
            return .value(Empty())
        default:
            return try await answerAboutAsk(call)
        }
    }

    private func answerAboutFile(_ call: HostCall) async throws -> CallReply {
        if call.method == RPCMethod.agentFileRead.name {
            return try readFile(try call.params(AgentFileReadParams.self).path, for: call.peer)
        }
        return .value(try await keepFile(try call.params(AgentFileParams.self), of: call))
    }

    private func keepFile(_ params: AgentFileParams, of call: HostCall) async throws -> AgentFileAnswer {
        do {
            let place = try files.begin(of: call.peer, atMost: call.peer.mostFilesOnTheirWay)
            defer { place.end() }
            return try await beginnings.keep(params, from: call.peer.device) {
                try await call.upload(params.upload, atMost: TerminalPaste.limit, patience: call.peer.uploadPatience)
            }
        } catch {
            await call.connection.discard(params.upload)
            throw error
        }
    }

    private func readFile(_ path: String, for peer: HostEngine.Peer) throws -> CallReply {
        guard let pastes = terminals.pastes else { throw HostError.refused(.notOnThisMachine) }
        let read = try reads.begin(of: peer, atMost: peer.mostFilesOnTheirWay)
        let bytes = try pastes.read(path)
        // Until the client took it all: files nobody takes would fill the memory.
        return .live { stream in
            try? await stream.write(bytes)
            read.end()
            stream.finish()
        }
    }

    private static func check(_ texts: [String], from peer: HostEngine.Peer) throws(HostError) {
        guard texts.reduce(0, { $0 + $1.utf8.count }) <= peer.longestText else { throw .refused(.tooLarge) }
    }

    private func answerAboutAsk(_ call: HostCall) async throws -> CallReply {
        let engine = try engine()
        switch call.method {
        case RPCMethod.agentPendingAsk.name:
            let id = try call.params(PendingAskParams.self).id
            return .streamed(try await engine.wholeAsk(id, for: call.origin, as: call.peer))
        case RPCMethod.agentAnswerAsk.name:
            let params = try call.params(PendingAskAnswerParams.self)
            return .value(try await engine.answerAsk(params, by: call.origin, as: call.peer))
        case RPCMethod.agentReturnAsk.name:
            // Open to every connection: it approves nothing, and a server's window comes over the socket.
            await engine.returnAsk(try call.params(PendingAskParams.self).id)
            return .value(Empty())
        default:
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: call.method)
        }
    }

    /// Hands `change` to the engine and waits until it is queued after the hooks read so far: the answer, and so the
    /// agent's start the client sends next, comes after it.
    private func queue(_ change: ToldWork.Change) async {
        await withCheckedContinuation { (queued: CheckedContinuation<Void, Never>) in
            if case .terminated = work.yield(ToldWork(change: change) { queued.resume() }) { queued.resume() }
        }
    }

    /// Hands `told` to the engine and waits until it is queued after the hooks read so far: the answer, and so the
    /// agent's program, comes after it.
    private func queue(
        _ told: AgentTurnParams,
        of agent: AgentKind?,
        endsWhenIdle: Bool = false,
        _ call: HostCall
    ) async {
        await withCheckedContinuation { (queued: CheckedContinuation<Void, Never>) in
            let fact = ToldTurnFact(told: told, agent: agent, endsWhenIdle: endsWhenIdle, origin: call.origin) {
                queued.resume()
            }
            // An engine that is gone takes nothing: the answer need not wait.
            if case .terminated = turns.yield(fact) { queued.resume() }
        }
    }
}
