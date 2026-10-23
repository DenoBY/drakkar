import AppKit
import DrakkarCore
import DrakkarState

/// The agent notices of a window, shown in the window's bottom-right notice stack, like every other notice.
///
/// Shown instead of the macOS banner while Drakkar is in front; the store decides which notices
/// exist, this only draws them and reports the ones the user closed or that faded.
@MainActor
final class AgentNoticeStack {
    private weak var window: NSWindow?
    private let store: AppStore
    private var shown: [(id: UUID, view: NoticeView)] = []

    init(window: NSWindow?, store: AppStore) {
        self.window = window
        self.store = store
    }

    /// Shows `notices` (newest first): new ones appear, gone ones close; the window's notice stack places them.
    func update(_ notices: [AgentNotice]) {
        let wanted = Set(notices.map(\.id))
        let gone = shown.filter { !wanted.contains($0.id) }
        shown.removeAll { !wanted.contains($0.id) }
        gone.forEach { $0.view.close() }
        guard let window else { return }
        for notice in notices.reversed() where !shown.contains(where: { $0.id == notice.id }) {
            let view = makeView(notice)
            view.show(in: window)
            shown.append((notice.id, view))
        }
    }

    private func makeView(_ notice: AgentNotice) -> NoticeView {
        // "claude created 3 workspaces" shows the parent's tab.
        let created = notice.kind == .workspacesCreated
        let dot: DotStyle =
            switch notice.kind {
            case .workspacesCreated: .working
            case .needsYou: .waiting
            case .finished: .done
            case .failed: .error
            }
        let open = NoticeLink(created ? "Show" : "Go to tab") { [weak store] in store?.openNotice(notice) }
        // What the agent asks: the verb muted, then the question, command or path; two lines at most.
        let view =
            if let ask = notice.ask {
                NoticeView(
                    mark: .dot(dot),
                    title: notice.title,
                    detail: ask.summary,
                    links: [open],
                    detailStyle: ask.isCode ? DesignTokens.Text.monoSmall : DesignTokens.Text.small,
                    detailLead: ask.verb.rawValue + " · ",
                    detailLines: 2
                )
            } else {
                NoticeView(dot: dot, title: notice.title, detail: notice.body, links: [open])
            }
        view.pausesOnHover = true
        view.onClose = { [weak store] in store?.dismissNotice(id: notice.id) }
        return view
    }
}
