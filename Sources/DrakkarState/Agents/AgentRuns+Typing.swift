import DrakkarModel
import DrakkarProtocol

@MainActor
package protocol AgentTyping: AnyObject {
    func textEntered(in pane: PaneModel)
    func pressed(_ key: TerminalKey, in pane: PaneModel)
}

extension AgentRuns: AgentTyping {
    package func textEntered(in pane: PaneModel) {
        if pane.noteTextEntered() { tellText(of: pane) }
    }

    /// A key that answers a question the agent has open there is no text left at its prompt.
    package func pressed(_ key: TerminalKey, in pane: PaneModel) {
        guard !hostNotices.asks.answer(by: key, ofAgent: pane.agentID), key.isText else { return }
        textEntered(in: pane)
    }

    /// An Inbox session's text goes with whether it is in sight (``InboxPanes``).
    func tellText(of pane: PaneModel) {
        guard inboxPanes.item(of: pane) == nil else { return }
        let view = AgentViewParams(agentID: pane.agentID, hasUnsentText: pane.hasUnsentText)
        // The host forgets the text at a prompt by itself.
        serverAgents.tellView(view, of: pane, again: pane.hasUnsentText)
    }
}
