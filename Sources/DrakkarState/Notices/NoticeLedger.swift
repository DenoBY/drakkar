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
        /// True when the listing told every notice standing, from no place or a place the journal no longer tells
        /// about: what is new is not known to be new since this Mac last looked.
        var complete = false

        var isEmpty: Bool { posted.isEmpty && dismissed.isEmpty }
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

/// Lists of several machines brought into one: each machine's in its own order, the machines' by time.
///
/// A machine's clock may be off this Mac's: what it stamps is read with the offset its handshake measured, when that
/// is more than ``tolerance``; closer clocks are taken as one, the gap being the network's.
enum MachineMerge {
    /// How far apart two clocks may be and count as one.
    static let tolerance: TimeInterval = 2

    /// One machine's list.
    struct Source<Item> {
        /// The machine, which orders items of the same moment.
        var machine: String
        /// How far the machine's clock is ahead of this Mac's: its time minus this Mac's at its handshake.
        var offset: TimeInterval
        /// Its items in its own order: newest first.
        var items: [Item]

        init(machine: String, offset: TimeInterval = 0, items: [Item]) {
            self.machine = machine
            self.offset = offset
            self.items = items
        }
    }

    /// The items of `sources` newest first: each machine's in its own order, the machines' by the time each item has
    /// on this Mac's clock.
    ///
    /// - Parameters:
    ///   - sources: Each machine's items, newest first.
    ///   - time: When an item happened, by its machine's clock.
    /// - Returns: Every item, newest first.
    static func newestFirst<Item>(_ sources: [Source<Item>], time: (Item) -> Date) -> [Item] {
        var heads = sources.map { _ in 0 }
        var merged: [Item] = []
        merged.reserveCapacity(sources.reduce(0) { $0 + $1.items.count })
        while true {
            var best: (source: Int, time: Date)?
            for (index, source) in sources.enumerated() where heads[index] < source.items.count {
                let offset = abs(source.offset) > tolerance ? source.offset : 0
                let at = time(source.items[heads[index]]).addingTimeInterval(-offset)
                guard let current = best else {
                    best = (index, at)
                    continue
                }
                if at > current.time || (at == current.time && source.machine < sources[current.source].machine) {
                    best = (index, at)
                }
            }
            guard let best else { return merged }
            merged.append(sources[best.source].items[heads[best.source]])
            heads[best.source] += 1
        }
    }
}
