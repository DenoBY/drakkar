import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// The backlog of one project root: its tasks, kept between launches.
///
/// Until the saved backlog is read, nothing is written, so the file is never replaced by an empty
/// backlog; events of workspaces wait and apply once it is read.
@Observable
package final class BacklogStore {
    /// The project's root, normalized.
    package let root: String
    package private(set) var backlog = Backlog()
    /// True once the saved backlog is read.
    package private(set) var isLoaded = false
    /// The tasks whose workspace Start agent is creating; not saved.
    package private(set) var starting: Set<Int> = []
    /// Tells whether the project lists the workspace at a normalized path: such a workspace holds its task.
    ///
    /// ``AppStore`` fills it.
    @ObservationIgnored var isListed: (String) -> Bool = { _ in false }
    /// Tells whether the Delete of a trash batch can still be undone; the saved backlog forgets the others.
    ///
    /// ``AppStore`` fills it from the trash; none by default, as Undo ends when Drakkar quits.
    @ObservationIgnored var isUndoable: (UUID) -> Bool = { _ in false }
    /// The time of new tasks and of Done; tests set it.
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored private let storage: (any BacklogStorage)?
    @ObservationIgnored private var waitingEvents: [BacklogEvent] = []
    @ObservationIgnored private var loading: Task<Void, Never>?

    /// Creates the store of the project at the normalized `root`; `storage` `nil` keeps it only while
    /// Drakkar runs.
    init(root: String, storage: (any BacklogStorage)?) {
        self.root = root
        self.storage = storage
    }

    package var tasks: [BacklogTask] { backlog.tasks }

    /// The number of tasks in Todo.
    package var todoCount: Int {
        backlog.tasks.count { $0.status == .todo }
    }

    /// The task numbered `number`.
    package func task(_ number: Int) -> BacklogTask? {
        backlog.task(number)
    }

    /// True while a workspace the project lists holds the task: Move to, Status and Delete are off.
    package func isHeld(_ task: BacklogTask) -> Bool {
        task.isHeld(listed: isListed)
    }

    // MARK: - Loading

    /// Starts reading the saved backlog, once.
    func startLoading() {
        guard loading == nil else { return }
        loading = Task { await read() }
    }

    /// Reads the saved backlog, or waits for the read already started.
    package func load() async {
        startLoading()
        await loading?.value
    }

    private func read() async {
        backlog = await storage?.load(project: root) ?? Backlog()
        isLoaded = true
        // A Delete of an earlier run has no Undo any more: its batch left the trash with that run.
        let gone = Set(backlog.tasks.compactMap(\.deletion?.batch)).filter { !isUndoable($0) }
        let events = gone.map(BacklogEvent.batchPurged) + waitingEvents
        waitingEvents = []
        var changed = false
        for event in events where backlog.apply(event, listed: isListed) { changed = true }
        if changed { save() }
    }

    // MARK: - Changes

    /// Adds a task at the top of Todo.
    ///
    /// - Throws: ``BacklogError/emptyTitle``, ``BacklogError/notLoaded``.
    /// - Returns: The new task.
    @discardableResult
    package func add(
        title: String,
        body: String = "",
        label: BacklogLabel? = nil,
        projects: [String] = []
    ) throws(BacklogError) -> BacklogTask {
        let now = now()
        return try change { backlog throws(BacklogError) in
            try backlog.add(title: title, body: body, label: label, projects: projects, at: now)
        }
    }

    /// Replaces a task's title and description.
    ///
    /// - Throws: ``BacklogError``.
    package func edit(_ number: Int, title: String, body: String) throws(BacklogError) {
        try change { backlog throws(BacklogError) in try backlog.edit(number, title: title, body: body) }
    }

    /// Sets or clears a task's label.
    ///
    /// - Throws: ``BacklogError``.
    package func setLabel(_ label: BacklogLabel?, of number: Int) throws(BacklogError) {
        try change { backlog throws(BacklogError) in try backlog.setLabel(label, of: number) }
    }

    /// Sets the projects of a folder of several repositories a task belongs to.
    ///
    /// - Throws: ``BacklogError``.
    package func setProjects(_ projects: [String], of number: Int) throws(BacklogError) {
        try change { backlog throws(BacklogError) in try backlog.setProjects(projects, of: number) }
    }

    /// Moves a task by hand: Move to and Status.
    ///
    /// - Throws: ``BacklogError``: in progress is never by hand, and a listed workspace holds its task.
    package func move(_ number: Int, to status: BacklogStatus) throws(BacklogError) {
        let now = now()
        let listed = isListed
        try change { backlog throws(BacklogError) in
            try backlog.move(number, to: status, listed: listed, at: now)
        }
    }

    /// Removes a task its workspace does not hold.
    ///
    /// - Throws: ``BacklogError``.
    /// - Returns: The task and where it was, for ``restore(_:at:)``.
    @discardableResult
    package func delete(_ number: Int) throws(BacklogError) -> (task: BacklogTask, index: Int) {
        let listed = isListed
        return try change { backlog throws(BacklogError) in try backlog.delete(number, listed: listed) }
    }

    /// Puts a deleted task back where it was, for Undo.
    package func restore(_ task: BacklogTask, at index: Int) {
        try? change { backlog in backlog.restore(task, at: index) }
    }

    /// Puts a task in progress in a workspace or an agent's session in main.
    ///
    /// - Throws: ``BacklogError``: another listed workspace holds the task.
    package func take(_ number: Int, link: BacklogLink) throws(BacklogError) {
        let listed = isListed
        try change { backlog throws(BacklogError) in try backlog.take(number, link: link, listed: listed) }
    }

    /// Makes the changes of `body` all or none, such as an agent's status and fields at once: one refused leaves
    /// the backlog as it was.
    ///
    /// - Parameter body: Changes a copy of the backlog; it gets the time of Done and which workspaces the
    ///   project lists.
    /// - Throws: The first refusal of `body`, ``BacklogError/notLoaded``.
    func changeAll(
        _ body: (inout Backlog, Date, (String) -> Bool) throws(BacklogError) -> Void
    ) throws(BacklogError) {
        let now = now()
        let listed = isListed
        try change { backlog throws(BacklogError) in try body(&backlog, now, listed) }
    }

    /// Moves the tasks an event of a workspace or a Delete concerns; before the saved backlog is read,
    /// the event waits for it.
    package func record(_ event: BacklogEvent) {
        guard isLoaded else {
            waitingEvents.append(event)
            return
        }
        if backlog.apply(event, listed: isListed) { save() }
    }

    /// Marks the start of a task's workspace by Start agent.
    ///
    /// - Returns: False while one is being created for the task already.
    package func beginStart(of number: Int) -> Bool {
        starting.insert(number).inserted
    }

    /// Ends the start ``beginStart(of:)`` marked, created or not.
    package func endStart(of number: Int) {
        starting.remove(number)
    }

    /// Writes what waits to be kept, such as after an agent's change or before the app quits.
    package func flush() async {
        await storage?.flush()
    }

    /// Changes the backlog and keeps it for the next launch.
    private func change<Result>(
        _ body: (inout Backlog) throws(BacklogError) -> Result
    ) throws(BacklogError) -> Result {
        guard isLoaded else { throw .notLoaded }
        var changed = backlog
        let result = try body(&changed)
        if changed != backlog {
            backlog = changed
            save()
        }
        return result
    }

    private func save() {
        storage?.keep(backlog, project: root)
    }
}
