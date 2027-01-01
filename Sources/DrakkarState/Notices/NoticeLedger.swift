import DrakkarProtocol
import Foundation

/// What this Mac knows of the notices standing on one machine's host, and what each listing of them changed.
///
/// Pure: the feed that lists the host hands each listing here, in any order, and tests do the same without a host.
struct NoticeLedger: Sendable, Hashable {
    /// What a listing changed of what is known.
    struct Change: Sendable, Hashable {
        /// The notices this Mac did not know of, oldest first.
        var posted: [HostNotice] = []
        /// The notices known before that stand no more.
        var dismissed: [HostNotice] = []
        var seen: [SeenNotice] = []
        /// True when the listing told every notice standing, from no place or a place the journal no longer tells
        /// about: what is new is not known to be new since this Mac last looked.
        var complete = false

        var isEmpty: Bool { posted.isEmpty && dismissed.isEmpty && seen.isEmpty }
    }

    /// The notices standing as last listed, oldest first.
    private(set) var notices: [HostNotice] = []
    /// The place in the host's journal listed up to; `nil` before the first listing.
    private(set) var position: NoticePosition?

    /// A ledger that knows nothing standing yet and lists after `position`, the place kept from an earlier run.
    init(position: NoticePosition? = nil) {
        self.position = position
    }

    /// Takes a listing made after ``position``.
    ///
    /// A listing of the same journal that ends before the place already listed up to was made before another that
    /// came first: it changes nothing. One of another journal, or one that tells every notice standing, replaces what
    /// is known.
    ///
    /// - Returns: What it changed; `nil` for a listing that came too late.
    mutating func take(_ listing: HostNoticeList.Listing) -> Change? {
        if let position, listing.position.journal == position.journal, listing.position.seq < position.seq {
            return nil
        }
        let journalChanged = position.map { $0.journal != listing.position.journal } ?? false
        position = listing.position
        var change = Change(complete: listing.complete || journalChanged)
        if change.complete {
            let standing = Set(listing.notices.map(\.id))
            let known = Set(notices.map(\.id))
            change.dismissed = notices.filter { !standing.contains($0.id) }
            change.posted = listing.notices.filter { !known.contains($0.id) }
            notices = listing.notices
            return change
        }
        change.seen = listing.seen
        let gone = Set(listing.dismissed)
        change.dismissed = notices.filter { gone.contains($0.id) }
        notices.removeAll { gone.contains($0.id) }
        let known = Set(notices.map(\.id))
        change.posted = listing.notices.filter { !known.contains($0.id) }
        notices += change.posted
        notices.sort { $0.seq < $1.seq }
        return change
    }
}
