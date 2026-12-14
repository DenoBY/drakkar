import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The flows of the machine's agents: the copy of the Mac's flows the engine keeps (`flows.sync`), the plugins built
// from it (`flows.plugins`, `HostEngine+FlowPlugins`), the checks of their lines (`/flow`), their Always rules at a
// session's start, and the changes the agents ask for, which wait for a client of the Mac (`flows.proposals`). All of
// it works with no client connected.
extension HostEngine {
    // MARK: - Calls

    /// Answers `flows.*` on the engine, so a change of the copy or of the proposals and its event take their places in
    /// one step.
    func answerFlows(_ id: RequestID, _ method: String, _ message: [UInt8], on connection: FrameConnection) {
        do throws(RPCErrorObject) {
            switch method {
            case RPCMethod.flowsSync.name:
                let copy = try RPCCoding.decode(RPCRequest<FlowsCopy>.self, from: message).params
                let changed = copy != flows.copy
                flows.keep(copy)
                if changed {
                    publish(.flows, key: "", kind: FlowsEventKind.synced, payload: .string(copy.version))
                    linkFlowPlugins(of: nil)
                }
                reply(id, Empty(), on: connection)
            case RPCMethod.flowsPlugins.name:
                let params = try RPCCoding.decode(RPCRequest<FlowPluginsParams>.self, from: message).params
                Task {
                    let folders = await self.flowPluginFolders(of: params.roots)
                    self.reply(id, folders, on: connection)
                }
            case RPCMethod.flowsProposals.name:
                reply(id, flows.proposals, on: connection)
            case RPCMethod.flowsProposalsTake.name:
                let params = try RPCCoding.decode(RPCRequest<FlowProposalsTakeParams>.self, from: message).params
                // A repeat finds them gone: taking twice changes nothing.
                forget(flows.take(Set(params.ids)))
                reply(id, Empty(), on: connection)
            default:
                throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            }
        } catch {
            send(RPCFailure(id: id, error: error), on: connection)
        }
    }

    /// The state of the `flows` topic.
    func flowsSnapshot() -> JSONValue {
        let state = FlowsTopicSnapshot(version: flows.copy?.version, proposals: flows.proposals)
        return (try? JSONValue(encoding: state)) ?? .null
    }

    // MARK: - Proposals

    /// Keeps a change of the flows the agent in the pane `agentID` asks for until a client of the Mac takes it.
    ///
    /// Every client is told: the Mac applies it as its own agent's change, so what runs something waits for Allow
    /// there. Nothing changes in the engine's copy meanwhile. The entry point of the agents' flow tools.
    ///
    /// - Parameters:
    ///   - change: The change.
    ///   - agent: The agent that asks for it.
    ///   - agentID: Its pane, `nil` for an agent outside one.
    /// - Returns: The proposal.
    @discardableResult
    package func propose(_ change: FlowProposalChange, by agent: AgentKind, agentID: String?) -> FlowProposal {
        let proposal = FlowProposal(
            agent: agent,
            agentID: agentID,
            workspace: agentID.flatMap(places.workspace(of:)),
            at: Timestamp(Date()),
            change: change
        )
        forget(flows.keep(proposal))
        if let payload = try? JSONValue(encoding: proposal) {
            publish(.flows, key: proposal.id.uuidString.lowercased(), kind: FlowsEventKind.proposed, payload: payload)
        }
        post(
            HostNotice(
                at: proposal.at,
                kind: .approval,
                subject: Self.noticeSubject(of: proposal.id),
                agent: agent,
                agentID: agentID,
                folder: proposal.workspace?.folder
            )
        )
        return proposal
    }

    /// Tells the clients that `proposals` no longer wait, and takes down their notices.
    private func forget(_ proposals: [FlowProposal]) {
        guard !proposals.isEmpty else { return }
        for proposal in proposals { dismissNotice(subject: Self.noticeSubject(of: proposal.id)) }
        let ids = proposals.map(\.id)
        guard let payload = try? JSONValue(encoding: FlowProposalsTakeParams(ids: ids)) else { return }
        publish(.flows, key: "", kind: FlowsEventKind.taken, payload: payload)
    }

    /// The subject of the notice of the proposal `id`.
    private static func noticeSubject(of id: UUID) -> String {
        "flowProposal:\(id.uuidString.lowercased())"
    }

    // MARK: - Rules and checks

    /// The Always rules of `project`, its own flow's added to the default flow's, for a session of `agent` starting
    /// there, from the engine's copy of the flows; `nil` without a copy, when no line runs there, and for an agent that
    /// runs no flows.
    func flowRules(ofProject project: URL, agent: AgentKind) async -> String? {
        guard let limit = adapters[agent]?.flowDialect?.rulesLimit, flows.copy != nil else { return nil }
        let assigned = await preferences.entry(for: project).flow
        // Re-read after await: a copy sent meanwhile is the one the session starts with.
        guard let context = flows.copy?.rulesContext(assigned: assigned, limit: limit) else { return nil }
        if context.omitted > 0 {
            platform.log.info("Always rules cut to \(limit) characters, \(context.omitted) left out")
        }
        return context.text
    }

    /// Answers the check of the flow line `request` names, within its line's budget: the empty answer once it passed,
    /// and the check stopped.
    ///
    /// - Returns: The agent's JSON output, empty when the line may not run or has nothing to say; 400 for a request
    ///   that names no line.
    nonisolated func flowCheckAnswer(_ request: HookRequest) async -> HookAnswer {
        guard let call = request.flow else { return .badRequest }
        return await Self.answer(within: call.deadline, else: .empty) {
            await self.flowCheckReply(request).map { .json([UInt8]($0)) } ?? .empty
        }
    }

    /// Runs the check of the flow line `request` names until the caller stops waiting, for a hook server that keeps
    /// the line's deadline itself, such as this Mac's.
    ///
    /// - Returns: The agent's JSON output, `nil` for an empty answer: the line does not apply, may not run, or has
    ///   nothing to say.
    package nonisolated func flowCheckReply(_ request: HookRequest) async -> Data? {
        guard let call = request.flow, let dialect = adapters[request.agent]?.flowDialect else { return nil }
        return await flowChecks.reply(to: Data(request.body), dialect: dialect) {
            await self.flowCheckTarget(ofAgent: request.agentID, call)
        }
    }

    /// The line `call` asks the check of and where it runs, as the engine has them now: the pane's workspace, what its
    /// project runs in the copy (``FlowsCopy/running(assigned:)``), the line only while it runs and reads as its hook
    /// was written.
    private func flowCheckTarget(ofAgent agentID: String?, _ call: FlowCheckCall) async -> FlowCheckTarget? {
        guard let agentID, let check = call.check, let place = places.workspace(of: agentID), flows.copy != nil else {
            return nil
        }
        let assigned = await preferences.entry(for: URL(filePath: place.project, directoryHint: .isDirectory)).flow
        // Re-read after await: the copy may have changed meanwhile.
        // Both flows of the project may have a check of one id: the fingerprint tells which the hook was written for.
        guard
            let line = flows.copy?.running(assigned: assigned)?.lines.first(where: {
                $0.id == call.line && $0.enabled && $0.checkFingerprint == check
            })
        else { return nil }
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        let added = (place.addedFolders ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
        return FlowCheckTarget(line: line, folder: folder, folders: [folder] + added)
    }
}
