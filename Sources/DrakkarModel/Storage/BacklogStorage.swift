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
    /// - Returns: The backlog; empty when nothing is kept or it cannot be read.
    func load(project: String) async -> Backlog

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
    /// free number.
    ///
    /// - Parameter backlog: The backlog as the host keeps it.
    /// - Returns: The new backlog.
    package func applied(to backlog: Backlog) -> Backlog {
        var tasks = backlog.tasks
        var next = max(backlog.nextNumber, nextNumber)
        ListChange.apply(self.tasks, to: &tasks, key: \.number) { task in
            defer { next += 1 }
            return task.numbered(next)
        }
        return Backlog(tasks: tasks, nextNumber: next)
    }
}

extension BacklogTask {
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
