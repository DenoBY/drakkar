import AppKit
import DrakkarCore
import DrakkarState

/// The agent notices of a window, stacked in its top right under the title bar, newest on top.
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

    /// Shows `notices` (newest first): new ones appear, gone ones close, the rest move into place.
    func update(_ notices: [AgentNotice]) {
        let wanted = Set(notices.map(\.id))
        let gone = shown.filter { !wanted.contains($0.id) }
        shown.removeAll { !wanted.contains($0.id) }
        gone.forEach { $0.view.close() }
        guard let window else { return }
        var top = CGFloat(DesignTokens.Size.titlebar) + Metrics.noticeInset
        var ordered: [(id: UUID, view: NoticeView)] = []
        for notice in notices {
            if let entry = shown.first(where: { $0.id == notice.id }) {
                entry.view.move(top: top)
                ordered.append(entry)
            } else {
                let view = makeView(notice)
                view.show(in: window, top: top)
                ordered.append((notice.id, view))
            }
            top += ordered[ordered.count - 1].view.frame.height + Metrics.noticeGap
        }
        shown = ordered
    }

    private func makeView(_ notice: AgentNotice) -> NoticeView {
        let view = NoticeView(
            dot: notice.kind == .needsYou ? .waiting : .done,
            title: notice.title,
            detail: notice.body,
            actionTitle: "Go to tab"
        ) { [weak store] in
            store?.openNotice(notice)
        }
        view.pausesOnHover = true
        view.onClose = { [weak store] in store?.dismissNotice(id: notice.id) }
        return view
    }
}
