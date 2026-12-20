import AppKit
import DrakkarState

extension NoticePresenter {
    /// A newer Drakkar: downloaded, with Restart now and What's new; found while automatic updates are off, with
    /// Install… and What's new; a background download that failed, with Retry.
    ///
    /// The stack shows the release's first change and how many more; a history row says when a downloaded one
    /// installs.
    func updateFace(_ update: UpdateNotice, of notice: Notice, inHistory: Bool) -> NoticeFace {
        let updates = store.appNotices.updates
        let whatsNew = whatsNewLink(update.offer)
        switch update.kind {
        case .ready:
            var face = NoticeFace(mark: .dot(.done), title: update.title)
            let restart = open("Restart now", of: notice) { [store, weak window] in
                guard let updates else { return }
                UpdateRestart.confirm(store: store, updates: updates, in: window)
            }
            if inHistory {
                face.text = "Installs when you quit Drakkar"
                face.links = links([restart, whatsNew], of: notice, inHistory)
            } else {
                showChanges(of: update, in: &face)
                face.links =
                    links([restart, whatsNew], of: notice, inHistory) + [.note("or it installs when you quit")]
            }
            return face
        case .available:
            var face = NoticeFace(mark: .dot(.done), title: update.title)
            showChanges(of: update, in: &face)
            let install = open("Install…", of: notice) { updates?.showWindow() }
            face.links = links([install, whatsNew], of: notice, inHistory)
            return face
        case .downloadFailed:
            var face = NoticeFace(mark: .dot(.error), title: update.title, text: update.detail)
            let retry = open("Retry", of: notice) { updates?.retry() }
            face.links = links([retry], of: notice, inHistory)
            return face
        }
    }

    /// The release's first change on one line, `+1 more` after it.
    private func showChanges(of update: UpdateNotice, in face: inout NoticeFace) {
        face.text = update.detail
        face.textLines = 1
        face.textMore = update.moreChanges > 0 ? "+\(update.moreChanges) more" : nil
    }

    /// What's new: the release's notes in a popover over the notice; the notice stays.
    private func whatsNewLink(_ offer: UpdateOffer) -> NoticeAction {
        var link = NoticeAction("What’s new", role: .open) { [weak window] in
            guard let window, let host = OverlayHost.of(window) else { return }
            let corner = NSRect(x: host.bounds.maxX - Metrics.noticeInset, y: host.bounds.maxY, width: 0, height: 0)
            WhatsNewPopover(offer).show(in: window, over: host.convert(corner, to: nil))
        }
        link.runOver = { notice in
            guard let window = notice.window else { return }
            WhatsNewPopover(offer).show(in: window, over: notice.convert(notice.bounds, to: nil))
        }
        return link
    }
}
