import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The reading of the agents' hooks off the engine's actor.
///
/// Hooks and status lines are read in the order their listener queued them (``HookOrder``), each parsed before the
/// engine's actor takes it in its turn; the answer to a file edit and the files of an agent's copy wait on none.
struct HookReading: Sendable {
    /// Reads the agents' hooks in the order their listener queued them.
    let order = HookOrder()
    let adapters: HostAgentAdapters
    /// The workspace of each agent pane, as the clients placed it.
    let places: AgentPlaces
    /// Where each agent may edit files.
    let editScopes: EditScopes
    /// Gives the agents' copies the files of their workspaces.
    let agentCopies: AgentCopyFiller
    /// The folders an agent writes in its normal work, writable from any workspace: the agents' own and the temporary.
    let alwaysWritable: [URL]
    /// The notes of moves that the agents of moved sessions read with their next prompt here.
    let moveNotes: MoveNotes
    let flowCheckNotices = RetiredFlowCheckNotices()
    let log: DrakkarLog
    /// When a hook comes (``AgentTurnTimings/now``).
    let now: @Sendable () -> Date

    func queueRead(_ request: HookRequest, for engine: some HookReadingEngine) -> HookOrder.Pending<HookReceipt> {
        let receivedAt = now()
        let read = order.enqueue { await readInOrder(request, receivedAt: receivedAt, for: engine) }
        // The answer to an edit waits for nothing queued after it.
        return .now { await answer(read.value(or: HookReceipt(answer: .empty)), to: request) }
    }

    /// Gives an agent's copy the synced and copied files of the workspace it was made from.
    ///
    /// The agent's `worktree-create` hook just made or reused the copy; the lists are its project's on this machine.
    /// What is not copied goes to the log, and the copy goes on without it.
    ///
    /// - Returns: False, nothing done, for a folder that is not such a copy, or synced files that could not be
    ///   linked: the hook then links the agent's own files itself.
    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        do {
            let result = try await agentCopies.fill(post.copy, reused: post.reused)
            for failure in result.failures {
                log.error("Not copied into an agent's copy", detail: "\(failure.path): \(failure.reason)")
            }
            return true
        } catch {
            log.error("Nothing given to an agent's copy", error: error)
            return false
        }
    }

    /// The body is parsed before the engine's actor takes it: a large hook holds up nothing else.
    func read(_ request: HookRequest, for engine: some HookReadingEngine) async -> HookReceipt {
        await answer(await readInOrder(request, receivedAt: now(), for: engine), to: request)
    }

    /// Reads a hook or a status line as ``read(_:for:)`` does, without its answer to an edit, as of `receivedAt`, when
    /// it came.
    private func readInOrder(_ request: HookRequest, receivedAt: Date, for engine: some HookReadingEngine) async
        -> HookReceipt
    {
        guard let input = HostAgents.parse(request, in: adapters) else {
            if request.route == .hook { log.error("Unreadable hook event") }
            return HookReceipt(answer: .badRequest)
        }
        var receipt = await engine.takeHook(input, of: request, receivedAt: receivedAt)
        receipt.edits = input.edits
        let read = receipt
        if let context = await engine.startContext(of: read, request) {
            receipt.answer = .json(context)
        }
        if request.agentID != nil, let reader = adapters[request.agent]?.hookReader, let note = moveNote(of: receipt) {
            receipt.answer = .json(reader.contextOutput(note, at: .prompt))
            receipt.reply = .context
        }
        return receipt
    }

    /// Answers a flow check of a session that started before agents ran the checks themselves: nothing is blocked, and
    /// the first one of each pane tells the user what to do.
    func retiredFlowCheckAnswer(to request: HookRequest) -> HookAnswer {
        guard let pane = request.agentID, let dialect = adapters[request.agent]?.agent.flowDialect,
            flowCheckNotices.isFirst(ofPane: pane)
        else { return .empty }
        return HookAnswer(output: dialect.hookNotice(RetiredFlowCheckNotices.text))
    }

    /// The note of the move a session's agent reads with its first prompt here, the prompt the hook just read told:
    /// the session came from another machine and its conversation names that machine's paths (``MoveNotes``); `nil`
    /// for any other hook, and for a session that did not move here or read its note already.
    private func moveNote(of receipt: HookReceipt) -> String? {
        guard let prompt = receipt.events.first(where: { $0.isPrompt && $0.subagentID == nil }) else { return nil }
        return moveNotes.take(prompt.sessionID, log: log)
    }

    /// The receipt of a read hook with its answer: the agent's refusal of an edit of any file outside the scope of the pane's
    /// place, as it is now (``EditScopes``); the receipt as it was for any other hook, and an agent placed nowhere.
    private func answer(_ receipt: HookReceipt, to request: HookRequest) async -> HookReceipt {
        guard !receipt.edits.isEmpty, let reader = adapters[request.agent]?.hookReader,
            let workspace = request.agentID.flatMap(places.workspace(of:)),
            let scope = await editScopes.scope(of: workspace)
        else { return receipt }
        let reasons = receipt.edits.lazy.compactMap { edit in
            EditScopeCheck.refusal(ofEditing: edit.path, cwd: edit.cwd, scope: scope, writable: alwaysWritable)
        }
        guard let reason = reasons.first else { return receipt }
        var answered = receipt
        answered.answer = .json(reader.editRefusal(reason))
        return answered
    }
}
