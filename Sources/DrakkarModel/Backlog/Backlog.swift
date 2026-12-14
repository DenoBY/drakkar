#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a change to the backlog was refused.
package enum BacklogError: Error, Sendable, Hashable {
    /// No task has the number.
    case noTask(Int)
    /// A task needs a title.
    case emptyTitle
    /// A task goes in progress only through an agent, never by hand.
    case notByHand
    /// The task is in progress in a workspace the project lists; it leaves it by Merge or Delete.
    case heldByWorkspace(BacklogWorkspace)
    /// The backlog is not read from disk yet.
    case notLoaded
}

extension BacklogError: UserFacingError {
    package var sentence: String {
        switch self {
        case .noTask(let number): "Task #\(number) is no longer in the backlog."
        case .emptyTitle: "A task needs a title."
        case .notByHand: "A task goes in progress only through an agent."
        case .heldByWorkspace(let workspace):
            "It’s in progress in workspace \(URL(filePath: workspace.path).lastPathComponent)."
        case .notLoaded: "The backlog is still being read. Try again in a moment."
        }
    }
}

/// Something that happened to a workspace or a Delete, which moves the tasks linked to it.
package enum BacklogEvent: Sendable, Hashable {
    /// The workspace at the normalized path was merged into main, by `commit` when it is known.
    case merged(workspace: String, commit: String?, at: Date)
    /// The workspace was merged into its parent workspace: its tasks go on in the parent.
    case mergedIntoParent(workspace: String, parent: BacklogWorkspace)
    /// The merge of a workspace that still lives is no longer seen: its done tasks are in progress again.
    case mergeUndone(workspace: String)
    /// The workspace was deleted without being merged into main, by the Delete of `batch`; `nil` for a
    /// Forget, which has no Undo.
    case deleted(workspace: String, batch: UUID?)
    /// The Undo of the Delete of `batch` brought its workspaces back.
    case deletionUndone(batch: UUID)
    /// The Delete of `batch` can no longer be undone.
    case batchPurged(UUID)
    /// The project `name` was added to the workspace of a folder of several repositories.
    case projectAdded(name: String, workspace: String)
    /// The task numbered `task` is worked on in `link` now: the workspace an agent made for it is there. Unlike
    /// ``Backlog/take(_:link:listed:)`` it waits for the saved backlog; like it, it leaves alone a task another
    /// listed workspace holds.
    case taken(task: Int, link: BacklogLink)
    /// The agent in the main checkout's pane `pane` went on in session `to` (`/clear`, `/resume`, a fork): its
    /// tasks follow it. A task linked to session `from` follows too, for a pane restored on launch under a new
    /// id; `nil` when another pane is still on that session.
    case sessionMoved(pane: UUID, from: String?, to: String)
    /// The workspace at the normalized path moved to another machine of the project, where it is `to`: its tasks go on
    /// there.
    case moved(workspace: String, to: BacklogWorkspace)
}

/// A project's backlog: its tasks, in the order the list shows them, and the next task's number.
package struct Backlog: Sendable, Hashable {
    package private(set) var tasks: [BacklogTask]
    /// The number the next task gets; numbers are never given twice.
    package private(set) var nextNumber: Int

    /// Creates a backlog of `tasks`, the next number past every task's.
    package init(tasks: [BacklogTask] = [], nextNumber: Int = 1) {
        self.tasks = tasks
        self.nextNumber = max(nextNumber, (tasks.map(\.number).max() ?? 0) + 1, 1)
    }

    /// True for a backlog that never had a task.
    package var isUnused: Bool {
        tasks.isEmpty && nextNumber == 1
    }

    /// The task numbered `number`.
    package func task(_ number: Int) -> BacklogTask? {
        tasks.first { $0.number == number }
    }

    // MARK: - Changes by the user or an agent

    /// Adds a task at the top of Todo.
    ///
    /// - Throws: ``BacklogError/emptyTitle`` for a title of only spaces.
    /// - Returns: The new task.
    @discardableResult
    package mutating func add(
        title: String,
        body: String = "",
        label: BacklogLabel? = nil,
        projects: [String] = [],
        at now: Date
    ) throws(BacklogError) -> BacklogTask {
        let title = try Self.checkedTitle(title)
        let task = BacklogTask(
            number: nextNumber,
            title: title,
            body: body,
            label: label,
            projects: projects,
            createdAt: now
        )
        nextNumber += 1
        tasks.insert(task, at: 0)
        return task
    }

    /// Puts a task removed by ``delete(_:listed:)`` back where it was, for Undo.
    package mutating func restore(_ task: BacklogTask, at index: Int) {
        guard self.task(task.number) == nil else { return }
        tasks.insert(task, at: min(max(index, 0), tasks.count))
        nextNumber = max(nextNumber, task.number + 1)
    }

    /// Replaces a task's title and description.
    ///
    /// - Throws: ``BacklogError/emptyTitle``, ``BacklogError/noTask(_:)``.
    package mutating func edit(_ number: Int, title: String, body: String) throws(BacklogError) {
        let title = try Self.checkedTitle(title)
        try change(number) { task in
            task.title = title
            task.body = body
        }
    }

    /// Sets or clears a task's label, which a workspace never holds back.
    ///
    /// - Throws: ``BacklogError/noTask(_:)``.
    package mutating func setLabel(_ label: BacklogLabel?, of number: Int) throws(BacklogError) {
        try change(number) { $0.label = label }
    }

    /// Sets the projects of a folder of several repositories a task belongs to.
    ///
    /// - Throws: ``BacklogError/noTask(_:)``.
    package mutating func setProjects(_ projects: [String], of number: Int) throws(BacklogError) {
        try change(number) { $0.projects = projects }
    }

    /// Moves a task by hand, as Move to and Status do: to Todo, which drops its link, or to Done.
    ///
    /// - Parameters:
    ///   - number: The task.
    ///   - status: Where it goes; in progress only through ``take(_:link:listed:)``.
    ///   - listed: Tells whether the project lists the workspace at a normalized path.
    ///   - now: When it happens, the time of Done.
    /// - Throws: ``BacklogError/notByHand`` for in progress, ``BacklogError/heldByWorkspace(_:)``,
    ///   ``BacklogError/noTask(_:)``.
    package mutating func move(
        _ number: Int,
        to status: BacklogStatus,
        listed: (String) -> Bool,
        at now: Date
    ) throws(BacklogError) {
        guard status != .inProgress else { throw .notByHand }
        try checkFree(number, listed: listed)
        try change(number) { task in
            guard task.status != status else { return }
            switch status {
            case .todo:
                task.status = .todo
                task.link = nil
                task.doneAt = nil
                task.commit = nil
                task.deletion = nil
            case .done:
                task.status = .done
                task.doneAt = now
                task.deletion = nil
            case .inProgress:
                break
            }
        }
    }

    /// Removes a task, which its workspace must not hold.
    ///
    /// - Throws: ``BacklogError/heldByWorkspace(_:)``, ``BacklogError/noTask(_:)``.
    /// - Returns: The task and where it was, for ``restore(_:at:)``.
    @discardableResult
    package mutating func delete(
        _ number: Int,
        listed: (String) -> Bool
    ) throws(BacklogError) -> (task: BacklogTask, index: Int) {
        try checkFree(number, listed: listed)
        guard let index = tasks.firstIndex(where: { $0.number == number }) else { throw .noTask(number) }
        return (tasks.remove(at: index), index)
    }

    /// Puts a task in progress in a workspace or an agent's session in main, for an agent that takes it.
    ///
    /// The Undo of an earlier Delete is forgotten: the task is worked on anew.
    ///
    /// - Throws: ``BacklogError/heldByWorkspace(_:)`` when another workspace the project lists holds it,
    ///   ``BacklogError/noTask(_:)``.
    package mutating func take(_ number: Int, link: BacklogLink, listed: (String) -> Bool) throws(BacklogError) {
        if let task = task(number), task.link != link { try checkFree(number, listed: listed) }
        try change(number) { task in
            task.status = .inProgress
            task.link = link
            task.doneAt = nil
            task.commit = nil
            task.deletion = nil
        }
    }

    /// Marks a task done by an agent, such as in main with its HEAD.
    ///
    /// - Throws: ``BacklogError/heldByWorkspace(_:)``, ``BacklogError/noTask(_:)``.
    package mutating func finish(
        _ number: Int,
        commit: String?,
        listed: (String) -> Bool,
        at now: Date
    ) throws(BacklogError) {
        try checkFree(number, listed: listed)
        try change(number) { task in
            task.status = .done
            task.doneAt = now
            task.commit = commit
            task.deletion = nil
        }
    }

    // MARK: - Events

    /// Moves the tasks an event concerns.
    ///
    /// - Parameters:
    ///   - event: What happened.
    ///   - listed: Tells whether the project lists the workspace at a normalized path: such a workspace keeps
    ///     its task from ``BacklogEvent/taken(task:link:)`` for another; none by default.
    /// - Returns: True when a task changed.
    @discardableResult
    package mutating func apply(_ event: BacklogEvent, listed: (String) -> Bool = { _ in false }) -> Bool {
        let before = tasks
        for index in tasks.indices { Self.apply(event, to: &tasks[index], listed: listed) }
        return tasks != before
    }

    private static func apply(_ event: BacklogEvent, to task: inout BacklogTask, listed: (String) -> Bool) {
        switch event {
        case .merged(let path, let commit, let now) where task.isWorked(in: path):
            task.status = .done
            task.doneAt = now
            task.commit = commit
        case .mergedIntoParent(let path, let workspace) where task.isWorked(in: path),
            .moved(let path, let workspace) where task.isWorked(in: path):
            task.link = .workspace(workspace)
        case .mergeUndone(let path) where task.status == .done && task.link?.workspace?.path == path:
            task.status = .inProgress
            task.doneAt = nil
            task.commit = nil
        case .deleted(let path, let batch) where task.isWorked(in: path):
            task.unlink(deletedBy: batch)
        case .deletionUndone(let batch) where task.status == .todo && task.deletion?.batch == batch:
            task.status = .inProgress
            task.link = task.deletion.map { .workspace($0.workspace) }
            task.deletion = nil
        case .batchPurged(let batch) where task.deletion?.batch == batch:
            task.deletion = nil
        case .projectAdded(let name, let path) where task.isWorked(in: path) && !task.projects.contains(name):
            task.projects.append(name)
        case .taken(let number, let link)
        where task.number == number && (task.link == link || !task.isHeld(listed: listed)):
            task.status = .inProgress
            task.link = link
            task.doneAt = nil
            task.commit = nil
            task.deletion = nil
        case .sessionMoved(let pane, let old, let new) where task.followsSession(pane: pane, from: old):
            task.link = .mainSession(paneID: pane, sessionID: new)
        default:
            break
        }
    }

    // MARK: - Helpers

    private mutating func change(_ number: Int, _ body: (inout BacklogTask) -> Void) throws(BacklogError) {
        guard let index = tasks.firstIndex(where: { $0.number == number }) else { throw .noTask(number) }
        body(&tasks[index])
    }

    private func checkFree(_ number: Int, listed: (String) -> Bool) throws(BacklogError) {
        guard let task = task(number) else { throw .noTask(number) }
        if task.isHeld(listed: listed), let workspace = task.link?.workspace { throw .heldByWorkspace(workspace) }
    }

    private static func checkedTitle(_ title: String) throws(BacklogError) -> String {
        let trimmed = title.trimming(.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyTitle }
        return trimmed
    }
}
