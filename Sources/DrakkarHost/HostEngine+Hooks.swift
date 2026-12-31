import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The intake of the agents' hooks: what the engine reads, it reads in the order the hooks' listener queued them
// (``HookOrder``).
extension HostEngine {
    package nonisolated var hookRoutes: Set<HookRoute> { role.hookRoutes }

    package nonisolated var hookAgents: Set<AgentKind> { Set(adapters.all.map(\.kind)) }

    /// Decides what becomes of each route on every machine, whose hook server only reads requests and writes answers.
    ///
    /// Called as the request is read whole, before any task starts: hooks and status lines are read in that order
    /// (``HookOrder``), the other routes wait on none.
    package nonisolated func queueHook(_ request: HookRequest, limits: HookLimits = .standard)
        -> HookOrder.Pending<HookAnswer>
    {
        guard hookRoutes.contains(request.route) else { return .now { .notFound } }
        switch request.route {
        case .copy:
            return .now { await self.copyAnswer(to: request, within: limits.copy) }
        case .reports:
            return .now {
                await EngineWork.reportsAnswer(to: request, within: limits.reportWait, from: self)
            } givenTooLate: {
                $0.settle?(false)
            }
        case .ask:
            let receivedAt = hooks.now()
            return .now {
                await EnginePendingAsks.hookAnswer(to: request, receivedAt: receivedAt, from: self)
            } givenTooLate: {
                $0.settle?(false)
            }
        case .flow:
            return .now { self.hooks.retiredFlowCheckAnswer(to: request) }
        case .mcp:
            return .now { await self.mcpAnswer(request) }
        case .env:
            return .now { await self.window.environments.answer(request) }
        case .hook, .statusLine:
            let read = queueRead(request)
            return .now { await read.value(or: HookReceipt(answer: .empty)).answer }
        }
    }

    package func receiveHook(_ request: HookRequest, limits: HookLimits = .standard) async -> HookAnswer {
        await queueHook(request, limits: limits).value(or: .empty)
    }

    package nonisolated func provideMCPTools(_ handler: any MCPToolHandler) {
        window.tools.set(handler)
    }

    package nonisolated func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) {
        window.environments.set(provider)
    }

    /// Queues forgetting the session `session` after every request queued before (``forgetAgentSession(_:)``).
    package nonisolated func queueForget(session: String) {
        _ = hooks.order.enqueue { await self.forgetAgentSession(session) }
    }

    /// Queues forgetting the agent of the pane `agentID`, which closed, after every request queued before
    /// (``agentGone(_:)``): it no longer keeps the machine awake.
    nonisolated func queueForget(agent agentID: String) {
        _ = hooks.order.enqueue { await self.agentGone(agentID) }
    }

    private nonisolated func copyAnswer(to request: HookRequest, within deadline: Duration) async -> HookAnswer {
        HookAnswer(await HookWaits.copy(request.body, within: deadline) { await self.hooks.fillAgentCopy($0) })
    }

    package nonisolated func queueRead(_ request: HookRequest) -> HookOrder.Pending<HookReceipt> {
        hooks.queueRead(request, for: self)
    }

    package nonisolated func readHook(_ request: HookRequest) async -> HookReceipt {
        await hooks.read(request, for: self)
    }

    /// Queues a fact a client told about a pane's turn after every hook queued before it
    /// (``EngineTurns/takeTold(_:on:)``), and lets the client's call answer.
    nonisolated func queueTold(_ told: ToldTurnFact) {
        _ = hooks.order.enqueue {
            await self.isolated {
                $0.turns.takeTold(told, on: $0)
                $0.idleEnds.take(told, on: $0)
                $0.agentTerminals.take(told.told.fact, of: told.told.agentID, on: $0)
            }
        }
        told.queued()
    }

    /// Queues a fact the engine's own wait or check found about the turn of the pane `agentID` after every hook queued
    /// before it: a hook read first may make it no longer hold.
    nonisolated func queueTake(_ fact: AgentTurnFact, of agentID: String) {
        _ = hooks.order.enqueue { await self.isolated { $0.turns.take(fact, of: agentID, origin: nil, on: $0) } }
    }

    /// Takes what a client told of the workspaces its agents created, after the hooks read before it.
    nonisolated func queueWork(_ told: ToldWork) {
        _ = hooks.order.enqueue { await self.isolated { $0.work.takeWork(told.change, on: $0) } }
        told.queued()
    }

    func agentsSnapshot(of topic: EventTopic) -> JSONValue {
        switch topic {
        case .agents: turns.snapshot(terminals: agentTerminals.sessionsByAgent)
        case .agentStarts: creations.agentStartsSnapshot(on: self)
        case .pendingAsks: pendingAsks.snapshot
        case .terminals: agentTerminals.snapshot
        case .limits: (try? JSONValue(encoding: turns.accountLimits)) ?? .null
        case .openTabs: openTabs.snapshot
        case .setups: setups.snapshot
        default: .null
        }
    }

    nonisolated func queueLive(_ notice: AgentNotice) {
        _ = hooks.order.enqueue { await self.isolated { $0.turns.takeLive(notice, on: $0) } }
    }

    nonisolated func queueLive(_ running: [AgentPresence], of kind: AgentKind, inPane agentID: String) {
        _ = hooks.order.enqueue {
            await self.isolated { $0.turns.adopt(running, by: kind, of: agentID, on: $0) }
        }
    }

    /// Queues what a client played straight into its own store in place of an agent's hooks, as a test or a
    /// scenario's stand-in for an agent does, after every hook queued before it: the pane's turn and the machine's work
    /// take an event and the engine keeps a status line's usage, as for a hook it read, and tells neither: the client
    /// has them already.
    ///
    /// The notice an event brings is told, as for a hook.
    package nonisolated func queuePlayed(_ notice: AgentNotice) {
        _ = hooks.order.enqueue { await self.isolated { $0.turns.takePlayed(notice, on: $0) } }
    }

    /// Waits until every hook, fact and played notice queued before is taken, such as for a client that plays the
    /// registry after them.
    package nonisolated func waitForQueued() async {
        await hooks.order.enqueue {}.value(or: ())
    }

    /// Queues the end of the start of an agent whose prompt did not come, after every hook queued before it.
    ///
    /// - Parameters:
    ///   - agentID: The agent's pane.
    ///   - launch: Which start of its program waited for the prompt.
    nonisolated func queuePromptLapse(of agentID: String, launch: Int) {
        _ = hooks.order.enqueue { await self.isolated { $0.turns.lapsePrompt(of: agentID, launch: launch, on: $0) } }
    }

    nonisolated func queueStartLapse(of agentID: String, launch: Int) {
        _ = hooks.order.enqueue { await self.isolated { $0.turns.lapseStart(of: agentID, launch: launch, on: $0) } }
    }

    /// The workspace the client placed the agent pane `agentID` in, `nil` for a pane placed in none or not placed.
    package nonisolated func workspace(ofAgent agentID: String) -> AgentWorkspace? {
        places.workspace(of: agentID)
    }
}
