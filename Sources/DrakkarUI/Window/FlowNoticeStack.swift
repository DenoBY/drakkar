import AppKit
import DrakkarCore
import DrakkarState

/// The notices of flow changes agents made in a window's tabs: `✻ claude added a check · swift test`
/// with Allow, Show and Undo (`Settings.dc.html`, picture 2), in the window's notice stack.
///
/// The store decides which notices exist; this draws them and reports the ones that closed. They
/// last as long as an Undo notice and hold while the pointer is over them.
@MainActor
final class FlowNoticeStack {
    private weak var window: NSWindow?
    private let flows: FlowsStore
    private let hooks: WindowHooks
    private var shown: [(id: UUID, view: NoticeView)] = []

    init(window: NSWindow?, flows: FlowsStore, hooks: WindowHooks) {
        self.window = window
        self.flows = flows
        self.hooks = hooks
    }

    /// Shows `notices`: new ones appear, gone ones close.
    func update(_ notices: [FlowNotice]) {
        let wanted = Set(notices.map(\.id))
        let gone = shown.filter { !wanted.contains($0.id) }
        shown.removeAll { !wanted.contains($0.id) }
        gone.forEach { $0.view.close() }
        guard let window else { return }
        for notice in notices where !shown.contains(where: { $0.id == notice.id }) {
            let view = makeView(notice)
            view.show(in: window, lifetime: ReviewMetrics.undoNoticeLifetime)
            shown.append((notice.id, view))
        }
    }

    private func makeView(_ notice: FlowNotice) -> NoticeView {
        var links: [NoticeLink] = []
        if notice.awaitsAllow {
            let tip = "Turns it on: Drakkar will run this command in every project with this flow"
            links.append(
                NoticeLink("Allow", toolTip: tip) { [weak flows] in
                    Task { await flows?.allow(notice) }
                }
            )
        }
        links.append(
            NoticeLink("Show", toolTip: "Opens Settings › Flows on this change") { [weak hooks] in
                hooks?.showFlow?(notice.flow, notice.line)
            }
        )
        links.append(
            NoticeLink("Undo", toolTip: "Puts the flow back as it was") { [weak flows] in
                Task { await flows?.undo(notice) }
            }
        )
        let view = NoticeView(mark: .agent(notice.agent.mark), title: notice.title, detail: notice.detail, links: links)
        view.pausesOnHover = true
        view.onClose = { [weak flows] in flows?.dismissNotice(id: notice.id) }
        return view
    }
}
