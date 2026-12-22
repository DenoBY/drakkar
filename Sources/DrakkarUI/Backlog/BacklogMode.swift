import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The Backlog mode (⌘3) of the project window: the list of tasks under its filters with the card of the
/// selected one, or one task over the whole area; the mode has no side panel.
package final class BacklogMode: WorkAreaProvider {
    /// One controller per project, shared by its work area and status bar.
    private let controllers = NSMapTable<ProjectStore, BacklogController>.weakToStrongObjects()
    private weak var hooks: WindowHooks?
    /// The pasteboard ⌘C in the list copies tasks to; a scenario gives its own, to leave the user's alone.
    package var pasteboard: NSPasteboard = .general

    /// Creates the provider for ``WindowHooks/backlog``; `hooks` open files, the Git log and workspaces.
    package init(hooks: WindowHooks) {
        self.hooks = hooks
    }

    private func controller(for project: ProjectStore) -> BacklogController {
        if let controller = controllers.object(forKey: project) { return controller }
        let controller = BacklogController(project: project, hooks: hooks)
        controller.pasteboard = { [weak self] in self?.pasteboard ?? .general }
        controllers.setObject(controller, forKey: project)
        return controller
    }

    /// Returns the look of the project's backlog the mode shows, for a harness that sets it up.
    package func screen(of project: ProjectStore) -> BacklogScreen {
        controller(for: project).screen
    }

    package func makeSidebar(for project: ProjectStore) -> NSView? {
        nil
    }

    package func makeWorkArea(for project: ProjectStore) -> NSView {
        BacklogArea(controller: controller(for: project))
    }

    package func makeStatusBar(for project: ProjectStore) -> NSView? {
        BacklogStatusBar(controller: controller(for: project))
    }
}

/// What the Backlog's views do to the tasks of one project: the actions of its buttons, menus and keys.
@MainActor
final class BacklogController {
    // swiftlint:disable:previous ui_logic_whole_store - hands the project to the window's actions
    private static let log = DrakkarLog(.storage)
    private(set) weak var project: ProjectStore?
    private weak var hooks: WindowHooks?
    let screen = BacklogScreen()
    /// The window whose stack tells a refused change; its work area sets it.
    weak var window: NSWindow?
    /// Gives the pasteboard to copy tasks to, read at each copy.
    var pasteboard: () -> NSPasteboard = { .general }

    init(project: ProjectStore, hooks: WindowHooks?) {
        self.project = project
        self.hooks = hooks
    }

    var backlog: BacklogStore? { project?.rootBacklog }

    /// The machines of the tasks' workspaces and agents, for their labels.
    var machines: MachineMarks? { hooks?.machines }
    var tasks: [BacklogTask] { backlog?.tasks ?? [] }

    /// True until the saved backlog is read: the screen shows neither the list nor an empty backlog.
    var isReading: Bool { backlog.map { !$0.isLoaded } ?? false }

    func task(_ number: Int?) -> BacklogTask? {
        number.flatMap { backlog?.task($0) }
    }

    /// The tasks selected, in the order of the rows.
    var selectedTasks: [BacklogTask] { screen.selectedTasks(in: tasks) }

    /// The keymap the shown shortcuts come from.
    var keymap: [String: String] { project?.windowApp?.settings.keymap ?? [:] }

    // MARK: - Showing

    /// Leaves one task selected, its card beside the list.
    func select(_ number: Int?) {
        guard number != screen.selected || screen.isSeveral else { return }
        screen.selected = number
    }

    /// Shows a task over the whole work area (Open, ↵, a double click).
    func open(_ number: Int) {
        if screen.editing != number { screen.editing = nil }
        screen.selected = number
        screen.opened = number
    }

    /// Selects a task in the list, its card beside it, as Show on an agent's notice does: filters that hide it
    /// are cleared and its group unfolds.
    func reveal(_ number: Int) {
        guard let task = task(number) else { return }
        if !screen.visible(tasks).contains(where: { $0.number == number }) { screen.clearFilters() }
        screen.folded.remove(task.status)
        if screen.editing != number { screen.editing = nil }
        screen.opened = nil
        screen.selected = number
    }

    /// Goes back to the list, on the same row, its group unfolded: what Backlog in the bar and Esc do.
    func closeOpened() {
        if screen.status == nil, let task = task(screen.opened) { screen.folded.remove(task.status) }
        screen.editing = nil
        screen.opened = nil
    }

    // MARK: - Where a task is worked on

    /// Shows where a task in progress is worked on: its workspace, or the agent's tab in main.
    func goTo(_ task: BacklogTask) {
        guard let project else { return }
        switch task.link {
        case .workspace?: project.goToBacklogWorkspace(of: task)
        case .mainSession?: project.goToBacklogSession(of: task)
        case nil: break
        }
    }

    /// True when Go to workspace or Go to session has somewhere to go.
    func canGo(to task: BacklogTask) -> Bool {
        guard let project, task.status == .inProgress else { return false }
        switch task.link {
        case .workspace?: return project.backlogWorkspace(of: task) != nil
        case .mainSession?: return project.backlogPane(of: task) != nil
        case nil: return false
        }
    }

    /// The name of the workspace a task is or was worked on in, `main` for a session in main; `nil` for none.
    func placeName(of task: BacklogTask) -> String? {
        switch task.link {
        case .mainSession?:
            return "main"
        case .workspace(let workspace)?:
            if let listed = project?.backlogWorkspace(of: task) { return listed.name }
            if let branch = workspace.branch { return BranchName.withoutType(branch) }
            return URL(filePath: workspace.path).lastPathComponent
        case nil:
            return nil
        }
    }

    /// The branch of a task's workspace: `fix/git-log-keeps`.
    func branch(of task: BacklogTask) -> String? {
        project?.backlogWorkspace(of: task)?.branch ?? task.link?.workspace?.branch
    }

    /// The agent's status where a task in progress is worked on; idle once its tab or session is gone.
    func agentStatus(of task: BacklogTask) -> AgentStatus {
        guard let project else { return .idle }
        switch task.link {
        case .mainSession?:
            return project.backlogPane(of: task)?.displayStatus ?? .idle
        case .workspace?:
            guard let place = project.backlogPlace(of: task), let workspace = project.backlogWorkspace(of: task),
                place.tabState.tab(for: workspace) != nil
            else { return .idle }
            return place.status(of: workspace)
        case nil:
            return .idle
        }
    }

    /// The event of a task's workspace the user has not seen, ringing its dot.
    func unseenEvent(of task: BacklogTask) -> AgentStatus? {
        guard let place = project?.backlogPlace(of: task), let workspace = project?.backlogWorkspace(of: task) else {
            return nil
        }
        return place.unseenEvent(ofRow: workspace)
    }

    /// True for a task an agent works on in main, in a session that closed.
    func isSessionClosed(_ task: BacklogTask) -> Bool {
        guard case .mainSession? = task.link else { return false }
        return project?.backlogPane(of: task) == nil
    }

    // MARK: - Changes

    /// Makes a change of each of the tasks the backlog may refuse, as of a task an agent deleted meanwhile; the
    /// first refusal is told in the window, under `failure`.
    ///
    /// - Returns: What the changes it took gave, in the order of `numbers`.
    @discardableResult
    private func change<Value>(
        _ failure: String,
        of numbers: [Int],
        _ body: (Int) throws(BacklogError) -> Value
    ) -> [Value] {
        var refusal: BacklogError?
        var values: [Value] = []
        for number in numbers {
            do throws(BacklogError) {
                values.append(try body(number))
            } catch {
                refusal = refusal ?? error
            }
        }
        if let refusal { tell(failure, refusal) }
        return values
    }

    private func tell(_ failure: String, _ refusal: BacklogError) {
        Self.log.error(failure, error: refusal)
        let message = NoticeMessage(.error, title: failure, detail: ErrorText.of(refusal))
        NoticeStack.of(window)?.post(.message(message), category: nil, from: noticeSource)
    }

    /// True while a workspace the project lists holds the task: Move to, Status and Delete are off.
    func isHeld(_ task: BacklogTask) -> Bool {
        backlog?.isHeld(task) ?? false
    }

    /// Moves the tasks their workspaces do not hold to `status`.
    ///
    /// Selected rows the move hides leave the selection; when none shows any more, the row below the last of them
    /// takes it, else the one above. An edit or a task over the whole area keeps its task.
    func move(_ numbers: [Int], to status: BacklogStatus) {
        guard let backlog else { return }
        let moving = numbers.filter { number in
            task(number).map { $0.status != status && !isHeld($0) } ?? false
        }
        guard !moving.isEmpty else { return }
        let next = screen.selection(afterRemoving: Set(moving), in: backlog.tasks)
        change("Couldn’t move the task", of: moving) { number throws(BacklogError) in
            try backlog.move(number, to: status)
        }
        let rows = Set(screen.rows(backlog.tasks).map(\.number))
        // No row left: `keepSelection` remembers the task for when the filters show it again.
        if let next, screen.selection.isDisjoint(with: rows), screen.editing == nil, screen.opened == nil {
            screen.selected = next
        }
        screen.keepSelection(in: backlog.tasks)
    }

    func setLabel(_ label: BacklogLabel?, of numbers: [Int]) {
        guard let backlog else { return }
        change("Couldn’t label the task", of: numbers) { number throws(BacklogError) in
            try backlog.setLabel(label, of: number)
        }
    }

    /// Adds or takes off a project of a folder of several repositories, in the folder's order.
    func toggleProject(_ name: String, of number: Int) {
        guard let project, let backlog, let task = task(number) else { return }
        let chosen = task.projects.contains(name) ? task.projects.filter { $0 != name } : task.projects + [name]
        let ordered = project.backlogProjectNames.filter(chosen.contains)
        change("Couldn’t set the task’s projects", of: [number]) { number throws(BacklogError) in
            try backlog.setProjects(ordered, of: number)
        }
    }

    /// Deletes the tasks their workspaces do not hold to the trash of this session: one notice, whose Undo puts them
    /// back where they were.
    ///
    /// The held ones stay selected; with none, the row below the last deleted takes the selection, else the one above.
    func delete(_ numbers: [Int], in window: NSWindow?) {
        guard let backlog else { return }
        let free = numbers.filter { number in task(number).map { !isHeld($0) } ?? false }
        let next = screen.selection(afterRemoving: Set(free), in: backlog.tasks)
        let items = change("Couldn’t delete the task", of: free) { number throws(BacklogError) in
            let removed = try backlog.delete(number)
            return BacklogNotice.Item(task: removed.task, index: removed.index)
        }
        guard !items.isEmpty else { return }
        screen.forget(missingFrom: backlog.tasks)
        if free.count == numbers.count { screen.selected = next }
        screen.keepSelection(in: backlog.tasks)
        NoticeStack.of(window)?.post(.tasksDeleted(items), category: nil, from: noticeSource)
    }

    /// Puts the lines of the selected tasks on the pasteboard, in the order of the rows, with a notice.
    ///
    /// Several tasks copied leave the last of them selected.
    func copySelected(in window: NSWindow?) {
        let tasks = selectedTasks
        guard let first = tasks.first, let last = tasks.last else { return }
        let kind: CopyNotice.Kind =
            tasks.count == 1
            ? .task(number: first.number, title: first.title)
            : .tasks(numbers: tasks.map(\.number))
        CopyNotice.copy(screen.selectedLines(in: self.tasks), as: kind, in: window, pasteboard: pasteboard())
        if tasks.count > 1 { screen.selected = last.number }
    }

    /// Where the notices of the Backlog come from: its project, in the Backlog.
    private var noticeSource: NoticeSource? {
        guard var source = project?.noticeSource else { return nil }
        source.tabTitle = "Backlog"
        return source
    }

    // MARK: - Edit

    /// Starts editing a task's title and description.
    func beginEdit(_ number: Int) {
        screen.editing = number
    }

    /// Saves the edit; an empty title is not saved.
    ///
    /// - Returns: False when the edit stays open.
    @discardableResult
    func save(_ number: Int, title: String, body: String) -> Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let backlog else { return false }
        do {
            try backlog.edit(number, title: title, body: body)
        } catch {
            tell("Couldn’t save the task", error)
            return false
        }
        if screen.editing == number { screen.editing = nil }
        return true
    }

    func cancelEdit() {
        screen.editing = nil
    }

    // MARK: - Links

    /// Follows a link of a task's description: a file at its line in the task's workspace or main, the web.
    func follow(_ target: MarkdownLinkTarget, of task: BacklogTask, in window: NSWindow?) {
        switch target {
        case .external(let url):
            NSWorkspace.shared.open(url)
        case .fileLine(let reference):
            openFile(FileReference(path: reference.path, line: reference.line), of: task, in: window)
        case .file(let path, _):
            openFile(FileReference(path: path), of: task, in: window)
        case .anchor, .blocked:
            break
        }
    }

    private func openFile(_ reference: FileReference, of task: BacklogTask, in window: NSWindow?) {
        guard let project, let files = hooks?.files else { return }
        // A file of a task worked on on a server is in that place.
        let place = project.backlogPlace(of: task) ?? project
        let roots = [project.backlogWorkspace(of: task)?.path, place.main.path].compactMap(\.self)
        Task { [weak self, weak window] in
            guard !(await files.open(reference, in: place, inFirstOf: roots)) else { return }
            let message = NoticeMessage(.error, title: "File not found", detail: reference.path)
            NoticeStack.of(window)?.post(.message(message), category: nil, from: self?.noticeSource)
        }
    }

    /// Opens the Git log on the commit that finished a task.
    func showCommit(_ hash: String) {
        guard let project else { return }
        hooks?.perform(.showGitLog(project, .commit(hash, project: nil)))
    }
}

/// The work area of the Backlog mode: the list with the card, or one task over the whole area.
private final class BacklogArea: NSView {
    private let controller: BacklogController
    private let list: BacklogListScreen
    private let full: BacklogFullView
    private var loop: ObservationLoop?

    init(controller: BacklogController) {
        self.controller = controller
        list = BacklogListScreen(controller: controller)
        full = BacklogFullView(controller: controller)
        super.init(frame: .zero)
        addSubview(list)
        addSubview(full)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private var shownOpened: Int?

    private func render() {
        let screen = controller.screen
        if let project = controller.project, let number = project.viewState.backlogTaskToShow,
            controller.backlog?.isLoaded == true
        {
            project.viewState.backlogTaskShown()
            controller.reveal(number)
        }
        screen.forget(missingFrom: controller.tasks)
        screen.keepSelection(in: controller.tasks)
        let opened = screen.opened
        full.isHidden = opened == nil
        list.isHidden = opened != nil
        guard opened != shownOpened else { return }
        shownOpened = opened
        // Back from the task: the keys go to the list again, on the same row.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHiddenOrHasHiddenAncestor else { return }
            if opened == nil { self.list.focusList() } else { self.full.focus() }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { controller.window = window }
        if window != nil, !isHiddenOrHasHiddenAncestor { focusSoon() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        focusSoon()
    }

    private func focusSoon() {
        // After the window has finished switching modes, or the terminal keeps the keyboard.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHiddenOrHasHiddenAncestor else { return }
            if self.controller.screen.opened == nil { self.list.focusList() } else { self.full.focus() }
        }
    }

    // MARK: - Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, let window, !(OverlayHost.of(window)?.isPresenting ?? false) else {
            return false
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isReturn = event.keyCode == BacklogKey.enter || event.keyCode == BacklogKey.keypadEnter
        if flags == .command, isReturn {
            guard controller.screen.editing != nil else { return false }
            (controller.screen.opened == nil ? list.taskView : full).saveEdit()
            return true
        }
        if flags == .command, event.shortcutCharacters == "f", controller.screen.opened == nil {
            list.focusQuery()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func layout() {
        super.layout()
        list.frame = bounds
        full.frame = bounds
    }
}

/// Key codes the Backlog reads in `keyDown`, where Esc stays a key even while the app is not active.
enum BacklogKey {
    static let enter: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
    static let delete: UInt16 = 51
    static let down: UInt16 = 125
    static let up: UInt16 = 126
}

/// The status bar of the Backlog mode: the keys of the list or of the edit; over the task opened, its number
/// and status.
private final class BacklogStatusBar: SessionsBarView {
    private let controller: BacklogController
    private var rendering: VisibleRendering?

    init(controller: BacklogController) {
        self.controller = controller
        super.init(activities: controller.project?.windowApp?.activitiesApp.activities)
        rendering = VisibleRendering(self) { [weak self] in self?.render() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        rendering?.viewDidUnhide()
    }

    /// The keys of the list: Open only for one task, Delete only for several that are not all held.
    private var listHints: [KeyHint] {
        let tasks = controller.selectedTasks
        guard tasks.count > 1 else {
            return [
                KeyHint("↑↓", "select"), KeyHint("⇧↑↓", "extend"), KeyHint("↵", "open"), KeyHint("⌘C", "copy"),
                KeyHint("⌘F", "filter"), KeyHint("Esc", "clear filters"),
            ]
        }
        let deleteKey = Keymap.keys(of: .delete, in: controller.project?.windowApp?.settings.keymap ?? [:])
        let canDelete = tasks.contains { !controller.isHeld($0) }
        let delete = canDelete ? deleteKey.map { [KeyHint($0, "delete")] } ?? [] : []
        return [KeyHint("↑↓", "select"), KeyHint("⇧↑↓", "extend"), KeyHint("⌘C", "copy")] + delete
            + [KeyHint("⌘F", "filter"), KeyHint("Esc", "one task")]
    }

    private func render() {
        if controller.isReading {
            let loading = controller.backlog?.isLoadingShown == true
            show(left: loading ? [StatusText.make("Loading backlog…")] : [], right: [])
            return
        }
        let screen = controller.screen
        let editing = screen.editing != nil
        let editHints = KeyHintLine.attributed([KeyHint("⌘↵", "save"), KeyHint("Esc", "cancel")])
        if let opened = controller.task(screen.opened) {
            show(
                left: [StatusText.make("#\(opened.number) · \(opened.status.name)")],
                right: editing ? [editHints] : []
            )
            return
        }
        show(
            left: [],
            right: [editing ? editHints : KeyHintLine.attributed(listHints)]
        )
    }
}
