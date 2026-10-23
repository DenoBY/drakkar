import AppKit
import DrakkarCore
import DrakkarState

/// The notices of teardowns the trash purge ran for the projects of a window:
/// `ws-3 · teardown failed` with Run teardown again, Show full output and Erase anyway, which stays until
/// it is closed; `ws-3 · running teardown` or `ws-3 · erasing` meanwhile; `ws-3 erased` once it is gone.
///
/// The store decides which notices exist; this draws them and reports the ones that closed.
@MainActor
final class TeardownNoticeStack {
    private weak var window: NSWindow?
    private let store: AppStore
    private var shown: [(notice: TeardownNotice, view: NoticeView)] = []

    init(window: NSWindow?, store: AppStore) {
        self.window = window
        self.store = store
    }

    /// Shows `notices`: new ones appear, gone or replaced ones close.
    func update(_ notices: [TeardownNotice]) {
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
            let view = makeView(notice, in: window)
            view.show(in: window, lifetime: Self.lifetime(of: notice.kind))
            shown.append((notice, view))
        }
    }

    /// A failure stays until it is closed, as the folder waits in the trash; a result fades as usual.
    private static func lifetime(of kind: TeardownNotice.Kind) -> Duration {
        switch kind {
        case .failed, .running, .erasing, .leftover: ReviewMetrics.teardownNoticeLifetime
        case .erased: Metrics.noticeLifetime
        }
    }

    private func makeView(_ notice: TeardownNotice, in window: NSWindow) -> NoticeView {
        let view: NoticeView
        switch notice.kind {
        case .failed:
            view = NoticeView(
                mark: .dot(.waiting),
                title: notice.title,
                detail: notice.detail,
                links: Self.failedLinks(notice.entry, store: store, window: window)
            )
        case .running:
            view = NoticeView(
                mark: .pulsingDot(.working),
                title: notice.title,
                detail: notice.detail,
                links: [],
                detailStyle: DesignTokens.Text.monoSmall
            )
        case .erasing:
            view = NoticeView(mark: .pulsingDot(.working), title: notice.title, detail: notice.detail, links: [])
        case .erased:
            view = NoticeView(mark: .dot(.done), title: notice.title, detail: notice.detail, links: [])
        case .leftover:
            view = NoticeView(mark: .dot(.error), title: notice.title, detail: notice.detail, links: [])
        }
        view.pausesOnHover = true
        view.onClose = { [weak store] in store?.dismissTeardownNotice(id: notice.id) }
        return view
    }

    /// Run teardown again, Show full output, Erase anyway: the store replaces the notice with what follows.
    private static func failedLinks(_ entry: TrashedWorktree, store: AppStore, window: NSWindow) -> [NoticeLink] {
        [
            NoticeLink("Run teardown again", closesNotice: false) { [weak store] in
                Task { await store?.runTeardownAgain(entry) }
            },
            NoticeLink("Show full output", closesNotice: false) { [weak window] in
                guard let window else { return }
                FailedTeardownOutput.show(entry, in: window)
            },
            NoticeLink("Erase anyway", toolTip: FailedTeardownOutput.eraseHint, closesNotice: false) { [weak store] in
                Task { await store?.eraseWithoutTeardown(entry) }
            },
        ]
    }
}

/// Show full output of a teardown that failed at the purge, from its notice or from Workspace settings.
enum FailedTeardownOutput {
    /// The tooltip of Erase anyway.
    static let eraseHint = "Erases the folder without teardown; what it cleans up stays"

    /// Shows what the failed teardown of `entry` printed, `Teardown output` with the workspace's name.
    static func show(_ entry: TrashedWorktree, in window: NSWindow) {
        RunSetupDialog.output(
            entry.failedTeardown?.output ?? "",
            title: "Teardown output",
            emptyText: "The teardown printed nothing.",
            workspace: entry.workspaceName
        )
        .show(in: window)
    }
}
