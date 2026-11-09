#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A task of the agent's task list.
package struct TaskListEntry: Codable, Sendable, Hashable {
    /// Where the task stands.
    package enum Status: Codable, Sendable, Hashable {
        case pending
        case inProgress
        case completed
    }

    package var id: String
    package var subject: String
    package var status: Status

    package init(id: String, subject: String, status: Status) {
        self.id = id
        self.subject = subject
        self.status = status
    }
}

/// Consecutive calls that changed the agent's task list, shown as the tasks they touched.
package struct TaskListChange: Codable, Sendable, Hashable {
    /// The tasks the calls created, changed or listed, in list order, as they stand after the calls.
    package var tasks: [TaskListEntry]
    /// Tasks of the whole list after the calls that are done.
    package var done: Int
    /// Tasks of the whole list after the calls that are under way.
    package var inProgress: Int
    /// Tasks of the whole list after the calls that are not started.
    package var open: Int

    package init(tasks: [TaskListEntry], done: Int, inProgress: Int, open: Int) {
        self.tasks = tasks
        self.done = done
        self.inProgress = inProgress
        self.open = open
    }

    /// `3 tasks (1 done, 1 in progress, 1 open)`, the head of the task list; empty counts are left out.
    package var summary: String {
        let counts = [(done, "done"), (inProgress, "in progress"), (open, "open")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" }
        let head = TranscriptPhrase.plural(done + inProgress + open, "task")
        return counts.isEmpty ? head : "\(head) (\(counts.joined(separator: ", ")))"
    }
}
