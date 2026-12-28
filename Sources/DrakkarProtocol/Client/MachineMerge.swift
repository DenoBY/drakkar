#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Lists of several machines brought into one: each machine's in its own order, the machines' by time.
///
/// A machine's clock may be off the client's: what it stamps is read with the offset its handshake measured, when
/// that is more than ``tolerance``; closer clocks are taken as one, the gap being the network's.
package enum MachineMerge {
    /// How far apart two clocks may be and count as one.
    package static let tolerance: TimeInterval = 2

    /// One machine's list.
    package struct Source<Item> {
        /// The machine, which orders items of the same moment.
        package var machine: String
        /// How far the machine's clock is ahead of the client's: its time minus the client's at its handshake.
        package var offset: TimeInterval
        /// Its items in its own order: newest first.
        package var items: [Item]

        package init(machine: String, offset: TimeInterval = 0, items: [Item]) {
            self.machine = machine
            self.offset = offset
            self.items = items
        }
    }

    /// The items of `sources` newest first: each machine's in its own order, the machines' by the time each item has
    /// on the client's clock.
    ///
    /// - Parameters:
    ///   - sources: Each machine's items, newest first.
    ///   - time: When an item happened, by its machine's clock.
    /// - Returns: Every item, newest first.
    package static func newestFirst<Item>(_ sources: [Source<Item>], time: (Item) -> Date) -> [Item] {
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
