import Synchronization

/// The connection slots of a hook server, by pool.
package final class HookSlots: Sendable {
    private let sizes: [HookPool: Int]
    private let open = Mutex<[HookPool: Int]>([:])

    /// Creates the slots of each pool, as many as `limits` gives it.
    package init(limits: HookLimits) {
        sizes = Dictionary(uniqueKeysWithValues: HookPool.allCases.map { ($0, limits.size(of: $0)) })
    }

    /// Takes a general slot for a connection just accepted; `nil` when all are taken, and the connection is to be
    /// closed at once.
    package func admit() -> HookSlot? {
        take(.general) ? HookSlot(of: self) : nil
    }

    /// The slots of `pool` held now.
    package func count(in pool: HookPool) -> Int {
        open.withLock { $0[pool] ?? 0 }
    }

    fileprivate func take(_ pool: HookPool) -> Bool {
        open.withLock { open in
            guard open[pool, default: 0] < sizes[pool, default: 0] else { return false }
            open[pool, default: 0] += 1
            return true
        }
    }

    fileprivate func give(_ pool: HookPool) {
        open.withLock { $0[pool, default: 0] -= 1 }
    }
}

/// The slot one connection holds: general until its admitted head moves it to its route's pool.
package final class HookSlot: Sendable {
    private struct Held {
        var pool = HookPool.general
        var released = false
    }

    private let slots: HookSlots
    private let held = Mutex(Held())

    fileprivate init(of slots: HookSlots) {
        self.slots = slots
    }

    /// Takes a slot of `pool` and gives back the one held.
    ///
    /// - Returns: `false` when `pool` is full or the slot was given back; the slot held stays as it was.
    package func move(to pool: HookPool) -> Bool {
        held.withLock { held in
            guard !held.released else { return false }
            guard held.pool != pool else { return true }
            guard slots.take(pool) else { return false }
            slots.give(held.pool)
            held.pool = pool
            return true
        }
    }

    /// Gives the slot back; a slot given back already stays so.
    package func release() {
        held.withLock { held in
            guard !held.released else { return }
            held.released = true
            slots.give(held.pool)
        }
    }
}
