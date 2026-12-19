import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Reports of the workspaces an agent created for its end of turn, which wake it with them; they count as given only
/// once the answer went out (``settle``).
package struct WorkspaceReportsAnswer: Sendable {
    /// The text that wakes the agent.
    package var text: String
    /// Called once: true when the reply was written to the agent's hook, false when it never was, such as when the
    /// hook went away first.
    package var settle: @Sendable (_ sent: Bool) -> Void

    package init(text: String, settle: @escaping @Sendable (_ sent: Bool) -> Void) {
        self.text = text
        self.settle = settle
    }
}

/// The replies of the hook routes that wait on work, `/flow`, `/copy` and `/reports`, the same on the Mac's hook server
/// and a server's listener: each only writes them.
package enum HookWaits {
    /// The reply to `/flow`: the output `check` gives of the flow line's check, before the agent's hook gives up.
    ///
    /// - Returns: The agent's JSON output; `nil`, an empty reply that decides nothing, when the line has nothing to say
    ///   and once `deadline` passed first: `check` is cancelled, and the reply goes without waiting for it to wind down.
    package static func flow(within deadline: Duration, check: @escaping @Sendable () async -> Data?) async -> Data? {
        await TimeLimit.run(within: deadline, check) ?? nil
    }

    /// The reply to `/copy`, whose body names the agent's copy `fill` gives the synced and copied files.
    ///
    /// - Returns: 400 for a body that names no copy; 200 once `fill` filled it, 404 when it did nothing for it, so
    ///   the hook links the agent's files itself; 202 once `deadline` passed first, before the hook's curl gives up:
    ///   `fill` is cancelled, and the reply goes without waiting for it to wind down.
    package static func copy(
        _ body: some Sequence<UInt8>,
        within deadline: Duration,
        fill: @escaping @Sendable (AgentCopyPost) async -> Bool
    ) async -> HookStatus {
        guard let post = AgentCopyPost(json: body) else { return .badRequest }
        return await TimeLimit.run(within: deadline) { await fill(post) ? HookStatus.ok : .notFound } ?? .accepted
    }

    /// The reply to `/reports` of the agent in the pane `agentID`: what `wait` gives unless `limit` passes first.
    ///
    /// An answer that comes in as the time runs out or after is settled as never sent, so its reports stay pending.
    ///
    /// - Returns: The reports; `nil`, an empty reply, for a request that names no pane, an agent with none to wait
    ///   for, and once `limit` passed.
    package static func reports(
        of agentID: String?,
        within limit: Duration,
        wait: @escaping @Sendable (String) async -> WorkspaceReportsAnswer?
    ) async -> WorkspaceReportsAnswer? {
        guard let agentID else { return nil }
        let given = Mutex<(answer: WorkspaceReportsAnswer?, isOver: Bool)>((nil, false))
        let finished = await TimeLimit.run(within: limit) { () -> Bool in
            let answer = await wait(agentID)
            let isKept = given.withLock { given in
                guard !given.isOver else { return false }
                given.answer = answer
                return true
            }
            if !isKept { answer?.settle(false) }
            return true
        }
        let answer = given.withLock { given in
            given.isOver = true
            return given.answer
        }
        guard finished != nil else {
            answer?.settle(false)
            return nil
        }
        return answer
    }
}
