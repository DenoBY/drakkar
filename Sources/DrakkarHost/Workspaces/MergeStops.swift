import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The stops of merges their askers no longer wait for, by the id each merge carries (``MergeParams/id``).
///
/// A stop can come before its merge: the two calls go side by side. A merge reads its stop at each check up to right
/// before git; past that point it goes on.
final class MergeStops: Sendable {
    /// Stops kept, oldest first; a stop whose merge never comes is dropped past ``kept``.
    private let stopped = Mutex<[UUID]>([])

    /// Stops kept for merges that have not come or not ended.
    static let kept = 64

    /// Stops the merge `id` names, or the one that comes with it.
    func stop(_ id: UUID) {
        stopped.withLock { stopped in
            guard !stopped.contains(id) else { return }
            stopped.append(id)
            if stopped.count > Self.kept { stopped.removeFirst() }
        }
    }

    /// True once the merge `id` names was stopped; never for a merge without an id.
    func isStopped(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return stopped.withLock { $0.contains(id) }
    }

    /// Forgets the stop of the merge `id` names, which ended.
    func end(_ id: UUID?) {
        guard let id else { return }
        stopped.withLock { $0.removeAll { $0 == id } }
    }
}
