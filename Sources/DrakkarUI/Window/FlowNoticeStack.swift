import AppKit
import DrakkarCore
import DrakkarState

/// The notices of flow changes agents made in a window's tabs: `✻ claude added a check · swift test`
/// with Allow, Show and Undo (`Settings.dc.html`, picture 2), in the window's notice stack.
///
/// The store decides which notices exist; this draws them and reports the ones that closed. They
/// last as long as an Undo notice and hold while the pointer is over them. A notice the store
/// changed (it lost its Allow when the line was saved again) is drawn again.
@MainActor
final class FlowNoticeStack {
    private weak var window: NSWindow?
    private let flows: FlowsStore
    private let hooks: WindowHooks
    private var shown: [(notice: FlowNotice, view: NoticeView)] = []

    init(window: NSWindow?, flows: FlowsStore, hooks: WindowHooks) {
        self.window = window
        self.flows = flows
        self.hooks = hooks
    }

    /// Shows `notices`: new ones appear, gone or changed ones close, changed ones appear again.
    func update(_ notices: [FlowNotice]) {
        let wanted = Set(notices)
        let gone = shown.filter { !wanted.contains($0.notice) }
        shown.removeAll { !wanted.contains($0.notice) }
        for entry in gone {
            // Closing a changed notice must not dismiss it from the store.
            entry.view.onClose = nil
            entry.view.close()
        }
        guard let window else { return }
        for notice in notices where !shown.contains(where: { $0.notice == notice }) {
            let view = makeView(notice)
            view.show(in: window, lifetime: ReviewMetrics.undoNoticeLifetime)
            shown.append((notice, view))
        }
    }

    private func makeView(_ notice: FlowNotice) -> NoticeView {
        var links: [NoticeLink] = []
        // Allow approves the command the title shows, so the title must show it uncut.
        if notice.awaitsAllow, NoticeView.titleFits(notice.title) {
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
        if notice.change != nil {
            links.append(
                NoticeLink("Undo", toolTip: "Puts the flow back as it was") { [weak flows] in
                    Task { await flows?.undo(notice) }
                }
            )
        }
        // A follow-up about a failed Allow or Undo keeps the agent's mark (board v182, picture 2).
        let view = NoticeView(mark: .agent(notice.agent.mark), title: notice.title, detail: notice.detail, links: links)
        view.pausesOnHover = true
        view.onClose = { [weak flows] in flows?.dismissNotice(id: notice.id) }
        return view
    }
}
