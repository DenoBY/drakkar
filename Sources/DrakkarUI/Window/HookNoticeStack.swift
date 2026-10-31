import AppKit
import DrakkarCore
import DrakkarState

/// The hook server notice of a window: the red "lost touch" one stays until Restart listening or ×,
/// the yellow "Listening again" and the red "claude can’t use Drakkar’s tools" until ×.
@MainActor
final class HookNoticeStack {
    private weak var window: NSWindow?
    private let store: AppStore
    private var shown: (id: UUID, view: NoticeView)?

    init(window: NSWindow?, store: AppStore) {
        self.window = window
        self.store = store
    }

    /// Shows `notice`, closing the one shown before when it differs.
    func update(_ notice: HookServerNotice?) {
        guard shown?.id != notice?.id else { return }
        shown?.view.close()
        shown = nil
        guard let notice, let window else { return }
        let view = makeView(notice)
        view.show(in: window, lifetime: Metrics.untilClosedLifetime)
        shown = (notice.id, view)
    }

    private func makeView(_ notice: HookServerNotice) -> NoticeView {
        let view: NoticeView
        switch notice.kind {
        case .lost:
            let restart = NoticeLink("Restart listening") { [weak store] in
                Task { await store?.restartListening() }
            }
            view = NoticeView(
                dot: .error,
                title: "Drakkar lost touch with \(AgentKind.defaultAgent.name)",
                detail: "The hook server stopped; statuses and flow checks pause.",
                links: [restart]
            )
        case .listeningAgain:
            view = NoticeView(
                dot: .waiting,
                title: "Listening again",
                detail: "Agents started earlier still use the old address: restart them to see their status."
            )
        case .toolsUnreachable(let agent, let version):
            // No link: the only way out is a Drakkar update.
            view = NoticeView(
                dot: .error,
                title: "\(agent.name) can’t use Drakkar’s tools",
                detail: Self.toolsUnreachableDetail(agent: agent, version: version)
            )
        }
        view.onClose = { [weak store] in store?.dismissHookNotice(id: notice.id) }
        return view
    }

    /// The detail of "claude can’t use Drakkar’s tools", with the version of the agent's program when known.
    static func toolsUnreachableDetail(agent: AgentKind, version: String?) -> String {
        let program = version.map { "\(agent.productName) \($0)" } ?? "This \(agent.productName)"
        return "\(program) stopped filling in Drakkar’s settings for its tools. "
            + "Agents can’t create or merge workspaces until Drakkar is updated."
    }
}
