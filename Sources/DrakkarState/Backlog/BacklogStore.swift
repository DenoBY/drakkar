import DrakkarModel
import DrakkarServices
import Foundation
import Observation
import os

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
    /// True once the read has taken longer than the loading delay: the screen says it is loading rather than show
    /// an empty backlog, and a quick read shows nothing in between.
    package private(set) var isLoadingShown = false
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
    /// How long the read may take before the screen says it is loading.
    @ObservationIgnored private let loadingDelay: Duration
    @ObservationIgnored private var loadingShown: Task<Void, Never>?
    private static let log = Logger(subsystem: "dev.drakkar", category: "backlog")

    /// Creates the store of the project at the normalized `root`; `storage` `nil` keeps it only while
    /// Drakkar runs.
    init(root: String, storage: (any BacklogStorage)?, loadingDelay: Duration = .milliseconds(300)) {
        self.root = root
        self.storage = storage
        self.loadingDelay = loadingDelay
    }

    isolated deinit {
        loadingShown?.cancel()
    }

    package var tasks: [BacklogTask] { backlog.tasks }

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
        let delay = loadingDelay
        loadingShown = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, let self, !self.isLoaded else { return }
            self.isLoadingShown = true
        }
    }

    /// Reads the saved backlog, or waits for the read already started.
    package func load() async {
        startLoading()
        await loading?.value
    }

    private func read() async {
        backlog = await storage?.load(project: root) ?? Backlog()
        isLoaded = true
        loadingShown?.cancel()
        loadingShown = nil
        if isLoadingShown { isLoadingShown = false }
        // A Delete of an earlier run has no Undo any more: its batch left the trash with that run.
        let gone = Set(backlog.tasks.compactMap(\.deletion?.batch)).filter { !isUndoable($0) }
        let events = gone.map(BacklogEvent.batchPurged) + waitingEvents
        waitingEvents = []
        let read = backlog
        for event in events { backlog.apply(event, listed: isListed) }
        save(from: read)
    }

    /// Reads the backlog again after another client changed it on the host.
    ///
    /// A change made here while it is read wins: the backlog is read again after it. A read that fails leaves
    /// the backlog as it is.
    package func reload() async {
        guard isLoaded, let storage else { return }
        while true {
            let before = backlog
            let read = await storage.load(project: root)
            // Re-check after await: a change made meanwhile went out after the read began.
            guard backlog == before else { continue }
            guard let read else {
                return Self.log.error("Reading the backlog again failed; it stays as it is")
            }
            backlog = read
            return
        }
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
        let previous = backlog
        if backlog.apply(event, listed: isListed) { save(from: previous) }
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
            let previous = backlog
            backlog = changed
            save(from: previous)
        }
        return result
    }

    /// Keeps the change from `previous` to the backlog for the next launch.
    private func save(from previous: Backlog) {
        guard backlog != previous else { return }
        storage?.keep(backlog, project: root, previous: previous)
    }
}
