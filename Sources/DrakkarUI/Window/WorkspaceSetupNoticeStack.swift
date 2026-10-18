import AppKit
import DrakkarCore
import DrakkarState

/// The notices of a window's workspace settings (`AppDialogs.dc.html`, workspace settings notices):
/// `✻ claude set up workspaces · backend` with Show and Undo after an agent saved them, and
/// `Workspaces of drakkar aren’t set up` with Ask claude, Set up… and Nothing to set up after
/// `create_workspaces` made workspaces in a project never set up.
///
/// The store decides which notices exist; this draws them and reports the ones that closed. They
/// last as long as an Undo notice and hold while the pointer is over them.
@MainActor
final class WorkspaceSetupNoticeStack {
    private weak var window: NSWindow?
    private let store: AppStore
    /// Opens Workspace settings of a project over its window.
    private let openSettings: (ProjectStore) -> Void
    private var shown: [(notice: WorkspaceNotice, view: NoticeView)] = []

    init(window: NSWindow?, store: AppStore, openSettings: @escaping (ProjectStore) -> Void) {
        self.window = window
        self.store = store
        self.openSettings = openSettings
    }

    /// Shows `notices`: new ones appear, gone ones close.
    func update(_ notices: [WorkspaceNotice]) {
        let wanted = Set(notices)
        let gone = shown.filter { !wanted.contains($0.notice) }
        shown.removeAll { !wanted.contains($0.notice) }
        for entry in gone {
            // Already gone from the store: closing it must not dismiss it again.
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

    private func makeView(_ notice: WorkspaceNotice) -> NoticeView {
        let name = store.project(at: notice.project)?.project.name ?? notice.project.lastPathComponent
        let show = NoticeLink("Show", toolTip: "Opens Workspace settings of \(name)") { [weak self] in
            self?.withProject(of: notice) { self?.openSettings($0) }
        }
        let view: NoticeView
        switch notice.kind {
        case .agentSaved:
            let undo = NoticeLink("Undo", toolTip: "Puts the workspace settings back as they were") { [weak store] in
                Task { await store?.undoWorkspaceSettings(notice) }
            }
            view = NoticeView(mark: agentMark(notice), title: notice.title, detail: notice.detail, links: [show, undo])
            view.toolTip = "Setup and teardown wait for Allow in Workspace settings"
        case .notSetUp(let notCopied):
            let links = [
                NoticeLink("Ask claude", toolTip: "Starts claude in a setup tab") { [weak self] in
                    self?.withProject(of: notice) { SetupAssistant.ask(in: $0) }
                },
                NoticeLink("Set up…", toolTip: "Opens Workspace settings of \(name)") { [weak self] in
                    self?.withProject(of: notice) { self?.openSettings($0) }
                },
                NoticeLink("Nothing to set up", toolTip: "Drakkar will not ask again for \(name)") { [weak self] in
                    self?.withProject(of: notice) { $0.markWorkspaceSetupAnswered() }
                },
            ]
            let detail = notCopied.isEmpty ? notice.detail : "Not copied: \(notCopied.listed)"
            view = NoticeView(mark: .dot(.waiting), title: notice.title, detail: detail, links: links)
        case .undoFailed:
            // A follow-up keeps the agent's mark, as the flow notices' do.
            view = NoticeView(mark: agentMark(notice), title: notice.title, detail: notice.detail, links: [show])
        }
        view.pausesOnHover = true
        view.onClose = { [weak store] in store?.dismissWorkspaceNotice(id: notice.id) }
        return view
    }

    private func agentMark(_ notice: WorkspaceNotice) -> NoticeView.Mark {
        notice.agent.map { .agent($0.mark) } ?? .dot(.waiting)
    }

    /// Runs `action` on the notice's project while it is open; a closed project's notice does nothing.
    private func withProject(of notice: WorkspaceNotice, _ action: (ProjectStore) -> Void) {
        guard let project = store.project(at: notice.project) else { return }
        action(project)
    }
}
