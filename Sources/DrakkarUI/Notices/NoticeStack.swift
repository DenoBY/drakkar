import AppKit
import DrakkarCore
import DrakkarState

/// The stack of notices at the bottom right of one window: what the notice center holds for the window,
/// drawn by its presenter, under every menu and popover.
///
/// The pointer over the stack holds the timers of all its notices, so none slides away under it; it also
/// posts the notices of the window's own actions, such as Copied.
@MainActor
package final class NoticeStack {
    let store: any NoticeStackApp
    /// The window of the center the stack shows.
    package let place: NoticeWindow
    package let presenter: NoticePresenter
    private weak var window: NSWindow?
    private var entries: [Entry] = []
    private var loop: ObservationLoop?
    /// Where the window's own notices come from when the poster names no source: the project in front.
    package var source: () -> NoticeSource = { .app }

    private struct Entry {
        let id: UUID
        let view: NoticeView
        /// True while it fades out: it keeps its place, its links no longer run.
        var isLeaving = false
    }

    /// Creates the stack of `window` and starts showing it.
    ///
    /// - Parameters:
    ///   - store: The app state, whose notice center the stack shows.
    ///   - window: The window it is drawn in.
    ///   - place: The window of the center it shows.
    ///   - presenter: Turns its notices into what they show.
    package init(store: any NoticeStackApp, window: NSWindow, place: NoticeWindow, presenter: NoticePresenter) {
        self.store = store
        self.window = window
        self.place = place
        self.presenter = presenter
        if let host = OverlayHost.of(window) {
            host.noticeStack = self
            host.onNoticeHover = { [weak self] over in
                guard let self else { return }
                let center = self.store.noticeCenter
                if over { center.hold(self.place) } else { center.release(self.place) }
            }
        }
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    /// The stack of `window`; `nil` for a window without one.
    package static func of(_ window: NSWindow?) -> NoticeStack? {
        guard let window else { return nil }
        return OverlayHost.of(window)?.noticeStack
    }

    /// Posts a notice of this window's own work to the center, which shows it here.
    ///
    /// - Parameters:
    ///   - content: What it tells.
    ///   - category: Its switches in Settings; `nil` for a reply to the user's own action, which always shows.
    ///   - source: Where it comes from; the project in front when `nil`.
    ///   - lifetime: How long it stays; `nil` for its kind's own.
    ///   - domainDeadline: When the thing its actions act on goes.
    /// - Returns: The notice that shows it.
    @discardableResult
    package func post(
        _ content: NoticeContent,
        category: NoticeCategory?,
        from source: NoticeSource? = nil,
        lifetime: NoticeLifetime? = nil,
        actionsLastUntil domainDeadline: ContinuousClock.Instant? = nil
    ) -> UUID {
        store.noticeCenter.post(
            content,
            category: category,
            from: source ?? self.source(),
            in: place,
            lifetime: lifetime,
            actionsLastUntil: domainDeadline
        )
    }

    // MARK: - Render

    private func render() {
        let notices = store.noticeCenter.stack(in: place)
        guard let window, let host = OverlayHost.of(window) else { return }
        let wanted = Dictionary(uniqueKeysWithValues: notices.map { ($0.id, $0) })
        var resized = false
        for index in entries.indices {
            let entry = entries[index]
            if let notice = wanted[entry.id], !entry.isLeaving {
                let before = entry.view.frame.height
                entry.view.update(presenter.face(of: notice))
                let height = entry.view.fittingHeight(width: Metrics.noticeWidth)
                if height != before {
                    entry.view.setFrameSize(NSSize(width: Metrics.noticeWidth, height: height))
                    resized = true
                }
            } else if !entry.isLeaving {
                entries[index].isLeaving = true
                leave(entry.view)
            }
        }
        let known = Set(entries.map(\.id))
        for notice in notices where !known.contains(notice.id) {
            entries.append(Entry(id: notice.id, view: makeView(notice)))
        }
        host.showNotices(entries.map(\.view))
        if resized { host.relayoutNotices() }
    }

    private func makeView(_ notice: Notice) -> NoticeView {
        let view = NoticeView(presenter.face(of: notice))
        let width = Metrics.noticeWidth
        view.frame = NSRect(x: 0, y: 0, width: width, height: view.fittingHeight(width: width))
        let id = notice.id
        view.onClose = { [weak self] in self?.store.noticeCenter.dismiss(id, reason: .closed) }
        return view
    }

    /// Fades out a notice that left the center's stack, then takes it off the window.
    private func leave(_ view: NoticeView) {
        view.isLeaving = true
        view.fadeOut { [weak self, weak view] in
            guard let self, let view else { return }
            self.entries.removeAll { $0.view === view }
            guard let window = self.window, let host = OverlayHost.of(window) else { return }
            host.showNotices(self.entries.map(\.view))
        }
    }
}
