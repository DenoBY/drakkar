import DrakkarCore
import DrakkarServices
import Foundation

/// An agent's notice in a window's stack, as the notice center holds it: its state or its backlog changes.
package struct AgentNotice: Identifiable, Sendable, Hashable {
    /// What the notice tells.
    package enum Kind: Sendable, Hashable {
        case needsYou
        case finished
        case failed
        case workspacesCreated
        case backlog
    }

    /// The notice in the center.
    package let id: UUID
    package let kind: Kind
    /// The tab the agent runs in; Go to tab opens it.
    package let tabID: UUID
    /// The window that shows the notice.
    package let windowID: UUID
    /// First line: project and tab; for a backlog notice, what the agent did.
    package let title: String
    /// Second line, the body of the macOS notification; for a backlog notice, where and which tasks.
    package let body: String
    /// What the agent asks, which the second line tells, for a notice of an agent that needs the user.
    package var ask: AgentAsk?
    /// The agent's changes to the backlog a notice of kind `backlog` tells of.
    package var backlog: BacklogNotice?
    /// How long the notice stays before it fades; `nil` for as long as every notice.
    package var lifetime: Duration?

    /// The agent notice that `notice` in `window` is; `nil` for any other notice.
    init?(_ notice: Notice, in window: NoticeWindow) {
        guard case .project(let windowID) = window, let tab = notice.source.tab else { return nil }
        switch notice.content {
        case .agent(let state):
            let kind: Kind =
                switch state.kind {
                case .needsYou: .needsYou
                case .finished: .finished
                case .failed: .failed
                case .workspacesCreated: .workspacesCreated
                }
            self.init(id: notice.id, kind: kind, tabID: tab, windowID: windowID, title: state.place, body: state.body)
            ask = state.ask
        case .backlog(let changes):
            self.init(
                id: notice.id,
                kind: .backlog,
                tabID: tab,
                windowID: windowID,
                title: changes.title,
                body: changes.detail
            )
            backlog = changes
        default:
            return nil
        }
    }

    private init(id: UUID, kind: Kind, tabID: UUID, windowID: UUID, title: String, body: String) {
        self.id = id
        self.kind = kind
        self.tabID = tabID
        self.windowID = windowID
        self.title = title
        self.body = body
    }
}
