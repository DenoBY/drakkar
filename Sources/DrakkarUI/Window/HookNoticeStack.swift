import AppKit
import DrakkarCore
import DrakkarState

/// The hook server notice of a window (`Errors.dc.html`, "Drakkar потерял связь с claude"): the red
/// "lost touch" one stays until Restart listening or ×; "Listening again" fades like any notice.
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
        switch notice.kind {
        case .lost:
            view.show(in: window, lifetime: Metrics.untilClosedLifetime)
        case .listeningAgain:
            view.pausesOnHover = true
            view.show(in: window, width: ReviewMetrics.wideNotice)
        }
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
                title: "Drakkar lost touch with claude",
                detail: "The hook server stopped; statuses and flow checks pause.",
                links: [restart]
            )
        case .listeningAgain:
            view = NoticeView(
                dot: .waiting,
                title: "Listening again",
                detail: "Agents started earlier still use the old address: restart them to see their status."
            )
        }
        view.onClose = { [weak store] in store?.dismissHookNotice(id: notice.id) }
        return view
    }
}
