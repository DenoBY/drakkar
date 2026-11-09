#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Keeps the backlogs of projects between launches, on the host of their machine.
package protocol BacklogStorage: Sendable {
    /// Reads the backlog kept for a project, with every change kept before.
    ///
    /// - Parameter project: The project's root, normalized.
    /// - Returns: The backlog, empty when nothing is kept; `nil` when it cannot be read.
    func load(project: String) async -> Backlog?

    /// Keeps the change from `previous` to `backlog`, task by task, over what other clients changed.
    ///
    /// Changes in a row go out together a moment later, off the caller's actor, one after the other.
    ///
    /// - Parameters:
    ///   - backlog: The backlog after the change.
    ///   - project: The project's root, normalized.
    ///   - previous: The backlog before it, as the caller last loaded or kept it.
    func keep(_ backlog: Backlog, project: String, previous: Backlog)

    /// Sends what waits to be kept and returns once it is.
    func flush() async

    /// Returns the projects whose backlog another client changed, as the host tells them: `nil` when the host
    /// cannot tell which, as when the subscription starts, so any may have changed.
    func changes() -> AsyncStream<String?>
}

extension BacklogStorage {
    /// No other client changes the backlogs.
    package func changes() -> AsyncStream<String?> {
        AsyncStream { $0.finish() }
    }
}

extension Backlog: Codable {
    private enum CodingKeys: String, CodingKey {
        case tasks, nextNumber
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tasks: try container.decode([BacklogTask].self, forKey: .tasks),
            nextNumber: try container.decode(Int.self, forKey: .nextNumber)
        )
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tasks, forKey: .tasks)
        try container.encode(nextNumber, forKey: .nextNumber)
    }
}

/// The changes of a backlog one client made: the host lays them over its own, so changes of other tasks by
/// other clients stay.
package struct BacklogChanges: Codable, Sendable, Hashable {
    package var tasks: [ListChange<BacklogTask, Int>]
    /// The number the client gives its next task; the host never takes it lower.
    package var nextNumber: Int

    package init(tasks: [ListChange<BacklogTask, Int>], nextNumber: Int) {
        self.tasks = tasks
        self.nextNumber = nextNumber
    }

    /// The changes that turn `old` into `new`.
    package init(from old: Backlog, to new: Backlog) {
        tasks = ListChange.between(old.tasks, new.tasks, key: \.number)
        nextNumber = new.nextNumber
    }

    /// True when they change nothing of `old`, the backlog they were made from.
    package func changeNothing(of old: Backlog) -> Bool {
        tasks.isEmpty && nextNumber <= old.nextNumber
    }

    /// Returns `backlog` with the changes laid over it.
    ///
    /// A task another client numbered the same meanwhile keeps its number; the added one gets the next
    /// free number. A task added before under its number, as by a change sent again, is not added twice: it is
    /// the same task to the millisecond, the precision the protocol carries.
    ///
    /// - Parameter backlog: The backlog as the host keeps it.
    /// - Returns: The new backlog, and the added tasks numbered anew: the number the client gave each, and the
    ///   one it has now.
    package func applied(to backlog: Backlog) -> (backlog: Backlog, renumbered: [Int: Int]) {
        var tasks = backlog.tasks
        var next = max(backlog.nextNumber, nextNumber)
        var renumbered: [Int: Int] = [:]
        ListChange.apply(
            self.tasks,
            to: &tasks,
            key: \.number,
            rekey: { task in
                defer { next += 1 }
                renumbered[task.number] = next
                return task.numbered(next)
            },
            isSame: { kept, added in kept.inMilliseconds == added.inMilliseconds }
        )
        return (Backlog(tasks: tasks, nextNumber: next), renumbered)
    }

    /// Returns the changes with each task's number the host gave in place of the client's own.
    ///
    /// - Parameter numbers: The number each task has on the host, by the number the client gave it.
    /// - Returns: The changes as the host numbers them.
    package func renumbered(_ numbers: [Int: Int]) -> BacklogChanges {
        guard !numbers.isEmpty else { return self }
        let number = { (old: Int) in numbers[old] ?? old }
        let tasks = tasks.map { change -> ListChange<BacklogTask, Int> in
            switch change {
            case .added(let task, let after): .added(task.numbered(number(task.number)), after: after.map(number))
            case .updated(let task): .updated(task.numbered(number(task.number)))
            case .removed(let old): .removed(number(old))
            }
        }
        return BacklogChanges(tasks: tasks, nextNumber: max(nextNumber, (numbers.values.max() ?? 0) + 1))
    }
}

extension BacklogTask {
    /// The task with its dates to the millisecond, as the protocol carries them.
    fileprivate var inMilliseconds: BacklogTask {
        var task = self
        task.createdAt = Self.milliseconds(createdAt)
        task.doneAt = doneAt.map(Self.milliseconds)
        return task
    }

    private static func milliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// The same task under another number.
    fileprivate func numbered(_ number: Int) -> BacklogTask {
        BacklogTask(
            number: number,
            title: title,
            body: body,
            label: label,
            projects: projects,
            status: status,
            createdAt: createdAt,
            doneAt: doneAt,
            link: link,
            commit: commit,
            deletion: deletion
        )
    }
}
