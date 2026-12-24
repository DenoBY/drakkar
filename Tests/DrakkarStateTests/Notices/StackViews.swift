import DrakkarModel
import DrakkarServices
import Foundation

@testable import DrakkarState

/// An agent's notice in a window's stack, as the tests read the notice center: its state or its backlog
/// changes.
struct AgentNotice: Identifiable, Hashable {
    enum Kind: Hashable {
        case needsYou
        case finished
        case failed
        case limit
        case workspacesCreated
        case backlog
    }

    let id: UUID
    let kind: Kind
    let tabID: UUID
    let windowID: UUID
    /// The project and tab; for a backlog notice, what the agent did.
    let title: String
    /// The body of the macOS notification; for a backlog notice, where and which tasks.
    let body: String
    var ask: AgentAsk?
    var backlog: BacklogNotice?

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
                case .limit: .limit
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
                body: "\(changes.place) · \(changes.titles)"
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

/// The notices of the windows' stacks by kind, as the tests check them, and the user's answers to them.
extension AppStore {
    /// The agent notices in the windows' stacks, newest first.
    var notices: [AgentNotice] {
        noticeCenter.stacks
            .flatMap { window, stack in stack.map { (window, $0) } }
            .sorted { $0.1.updatedAt > $1.1.updatedAt }
            .compactMap { window, notice in AgentNotice(notice, in: window) }
    }

    /// The agent notices `window` shows, newest first.
    func notices(in window: WindowModel) -> [AgentNotice] {
        noticeCenter.stack(in: .project(window.id)).reversed().compactMap { AgentNotice($0, in: .project(window.id)) }
    }

    /// Closes a notice with ×.
    func dismissNotice(id: UUID) {
        noticeCenter.dismiss(id, reason: .closed)
    }

    /// Go to tab on an agent notice.
    func openNotice(_ notice: AgentNotice) {
        guard let shown = noticeCenter.notice(notice.id) else { return }
        goToTab(of: shown)
    }

    /// Show on a backlog notice.
    func showBacklogNotice(_ notice: AgentNotice) {
        noticeCenter.acted(on: notice.id)
        guard let backlog = notice.backlog else { return }
        backlogs.showBacklog(of: backlog)
    }

    /// Undo on a backlog notice, while its actions are live.
    func undoBacklogNotice(_ notice: AgentNotice) {
        guard let shown = notice.backlog, let center = noticeCenter.notice(notice.id),
            noticeCenter.actionsLive(center)
        else { return }
        noticeCenter.acted(on: notice.id, undone: true)
        backlogs.undoBacklog(shown)
    }

    var requestNotices: [AgentRequestNotice] { noticeCenter.requests }

    /// The workspace settings notices in the windows' stacks, oldest first.
    var workspaceNotices: [WorkspaceNotice] {
        noticeCenter.stacks.values.flatMap { $0.compactMap(Self.workspaceNotice) }
    }

    /// The workspace settings notices shown in `window`, oldest first.
    func workspaceNotices(in window: WindowModel) -> [WorkspaceNotice] {
        noticeCenter.stack(in: .project(window.id)).compactMap(Self.workspaceNotice)
    }

    private static func workspaceNotice(of notice: Notice) -> WorkspaceNotice? {
        if case .workspace(let shown) = notice.content { shown } else { nil }
    }

    /// Closes the workspace settings notice `id` with ×.
    func dismissWorkspaceNotice(id: UUID) {
        let shown = noticeCenter.firstNotice { content in
            if case .workspace(let notice) = content { notice.id == id } else { false }
        }
        if let shown { noticeCenter.dismiss(shown.id, reason: .closed) }
    }

    /// The notices of teardowns the purge ran in the windows' stacks, oldest first, by the center's ids.
    var teardownNotices: [TeardownNotice] {
        noticeCenter.stacks.values.flatMap { $0.compactMap(Self.teardownNotice) }
    }

    /// The notices of teardowns the purge ran that `window` shows, oldest first.
    func teardownNotices(in window: WindowModel) -> [TeardownNotice] {
        noticeCenter.stack(in: .project(window.id)).compactMap(Self.teardownNotice)
    }

    private static func teardownNotice(of notice: Notice) -> TeardownNotice? {
        guard case .teardown(let shown) = notice.content else { return nil }
        return TeardownNotice(id: notice.id, entry: shown.entry, kind: shown.kind)
    }

    /// Closes a teardown notice with ×.
    func dismissTeardownNotice(id: UUID) {
        noticeCenter.dismiss(id, reason: .closed)
    }

    /// The newest hook server notice in a window's stack.
    var hookNotice: HookServerNotice? {
        noticeCenter.stacks
            .flatMap { window, stack in stack.compactMap { Self.hookNotice(of: $0, in: window) } }
            .last
    }

    /// The newest hook server notice `window` shows.
    func hookNotice(in window: WindowModel) -> HookServerNotice? {
        noticeCenter.stack(in: .project(window.id)).compactMap { Self.hookNotice(of: $0, in: .project(window.id)) }
            .last
    }

    /// Closes the hook server notice `id` with ×.
    func dismissHookNotice(id: UUID) {
        noticeCenter.dismiss(id, reason: .closed)
    }

    private static func hookNotice(of notice: Notice, in window: NoticeWindow) -> HookServerNotice? {
        guard case .hookServer(let kind) = notice.content else { return nil }
        let windowID: UUID? = if case .project(let id) = window { id } else { nil }
        return HookServerNotice(id: notice.id, kind: kind, windowID: windowID)
    }
}

/// The flow notices of the windows' stacks, as the tests check them.
extension FlowsStore {
    /// The flow notices in the windows' stacks, those folded in a burst too, oldest first: of joined changes,
    /// the latest.
    var notices: [FlowNotice] {
        app?.noticeCenter.stacks.values.flatMap { $0.flatMap(\.unfolded).compactMap(Self.latest) } ?? []
    }

    /// The flow notices shown in `window`, oldest first.
    func notices(in window: WindowModel) -> [FlowNotice] {
        app?.noticeCenter.stack(in: .project(window.id)).flatMap(\.unfolded).compactMap(Self.latest) ?? []
    }

    private static func latest(of notice: Notice) -> FlowNotice? {
        if case .flow(let notices) = notice.content { notices.last } else { nil }
    }

    var requestNotices: [AgentRequestNotice] {
        app?.noticeCenter.requests ?? []
    }

    /// Closes the flow notice `id` with ×.
    func dismissNotice(id: UUID) {
        let shown = app?.noticeCenter.firstNotice { content in
            if case .flow(let notices) = content { notices.contains { $0.id == id } } else { false }
        }
        if let shown { app?.noticeCenter.dismiss(shown.id, reason: .closed) }
    }
}

extension NoticeCenter {
    var requests: [AgentRequestNotice] {
        stacks.values.flatMap(\.self).compactMap {
            if case .agentRequest(let notice) = $0.content { notice } else { nil }
        }
    }
}
