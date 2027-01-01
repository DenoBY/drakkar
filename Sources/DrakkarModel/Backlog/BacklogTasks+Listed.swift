#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension [BacklogTask] {
    /// The tasks of `status` as its group lists them: Todo and In progress in the backlog's order, Done with the last
    /// done first.
    package func listed(in status: BacklogStatus) -> [BacklogTask] {
        let tasks = filter { $0.status == status }
        return status == .done ? tasks.lastDoneFirst : tasks
    }

    /// Ties, and tasks with no time of Done, keep their order.
    private var lastDoneFirst: [BacklogTask] {
        enumerated()
            .sorted { first, second in
                let left = first.element.doneAt ?? .distantPast
                let right = second.element.doneAt ?? .distantPast
                return left != right ? left > right : first.offset < second.offset
            }
            .map(\.element)
    }
}
