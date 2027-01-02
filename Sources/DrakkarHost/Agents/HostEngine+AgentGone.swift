import DrakkarProtocol

extension HostEngine {
    /// Forgets an agent that is gone without its session's end, such as one whose pane closed: it no longer keeps the
    /// machine awake, and its turn is followed no more.
    ///
    /// - Parameter key: The agent's pane, or its session outside one.
    package func agentGone(_ key: String) {
        if turns.knows(pane: key) {
            publish(.agentNotice(.gone(agentID: key), source: RPCMethod.agentForget.name), key: key)
        }
        turns.forget(key)
        idleEnds.forget(key)
        agentActions.agentGone(key)
        agentTerminals.agentGone(key, on: self)
        pendingAsks.turnChanged(of: key, on: self)
        // Its pane closed: a Delete waiting for the end of its turn goes with it, without a word.
        removals.dropDeferredDelete(of: key, tells: false, on: self)
        work.endReportWait(of: key, on: self)
        work.forgetAnswerMarks(of: key)
        awake.forget(key, on: self)
        work.scheduleCount(on: self)
    }
}
