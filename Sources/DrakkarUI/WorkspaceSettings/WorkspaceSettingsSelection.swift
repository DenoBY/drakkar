import DrakkarModel
import DrakkarState
import Observation

/// Whose settings Workspace settings show, and the edits kept while the card is open.
///
/// In the window of a folder of several repositories the card lists the folder and its projects over the
/// form (``ProjectStore/workspaceSettingsChoices``); each one picked keeps its form, edits and all, until Done
/// or Cancel. While the card is open, the project shown is counted in its
/// ``WorkspaceSettingsState/openCount``, and only it: an agent's save to another one shows a notice.
@Observable
final class WorkspaceSettingsSelection {
    /// The entries of the list; empty outside a folder of several repositories, where the card has none.
    let choices: [WorkspaceSettingsChoice]
    /// The entry shown; `nil` without a list.
    private(set) var selected: Int?
    /// The form shown.
    private(set) var form: WorkspaceSettingsForm
    /// The forms of the entries shown so far, by entry.
    private var forms: [Int: WorkspaceSettingsForm] = [:]
    /// The open list, as `SettingsSelect` wants it.
    var isMenuOpen = false
    /// What each project of the list waits for, by entry, as last read (``readWaits(of:)``); a project that
    /// waits for nothing has none.
    private(set) var waits: [Int: ProjectWaits] = [:]
    /// Counts reads of what each project waits for: only the latest one is kept.
    @ObservationIgnored private var waitReads: [Int: Int] = [:]
    /// The project counted as open while the card is.
    @ObservationIgnored private weak var counted: ProjectStore?
    @ObservationIgnored private var isCounting = false
    /// The folder whose window the card is over.
    @ObservationIgnored private weak var root: ProjectStore?
    /// Counts the entries picked: an entry still being read gives way to a later pick.
    @ObservationIgnored private var picks = 0
    /// Told when another entry's form comes on screen.
    @ObservationIgnored var onShow: ((WorkspaceSettingsForm) -> Void)?

    /// How long the card waits for a read before it shows anyway: a slow git does not hold it back.
    static let readLimit: Duration = .milliseconds(400)

    /// Shows `project`: in the list of its folder of several repositories when there is one.
    convenience init(project: ProjectStore) {
        let root = project.owner ?? project
        self.init(project: project, root: root, choices: root.workspaceSettingsChoices)
    }

    /// Shows `project` among `choices`, the list of the window of `root`; alone when it is none of them, such
    /// as a repository the folder has not read yet.
    init(project: ProjectStore, root: ProjectStore, choices: [WorkspaceSettingsChoice]) {
        self.root = root
        if let index = choices.firstIndex(where: { $0.store === project }) {
            self.choices = choices
            selected = index
            form = Self.form(for: choices[index], in: root)
            forms[index] = form
        } else {
            self.choices = []
            form = WorkspaceSettingsForm(project: project)
        }
    }

    private static func form(for choice: WorkspaceSettingsChoice, in root: ProjectStore) -> WorkspaceSettingsForm {
        let place: WorkspaceSettingsPlace =
            switch choice.kind {
            case .folder: .folder
            case .project where choice.store === root: .project
            case .project: .member(folder: root.project.name)
            }
        return WorkspaceSettingsForm(project: choice.store, place: place)
    }

    /// The form of every entry shown so far, the one on screen first.
    var shownForms: [WorkspaceSettingsForm] {
        [form] + forms.sorted { $0.key < $1.key }.map(\.value).filter { $0 !== form }
    }

    /// Shows the entry at `index`, with the edits it had when the card last showed it.
    func select(_ index: Int) {
        picks += 1
        guard choices.indices.contains(index), index != selected else { return }
        guard let next = forms[index] ?? root.map({ Self.form(for: choices[index], in: $0) }) else { return }
        forms[index] = next
        onShow?(next)
        selected = index
        form = next
        if isCounting { count(next.project) }
    }

    /// Shows the entry at `index` once its form has read the list, so the card changes height once; after
    /// ``readLimit`` at the latest.
    func selectOnceRead(_ index: Int) {
        picks += 1
        guard choices.indices.contains(index), index != selected else { return }
        guard let next = forms[index] ?? root.map({ Self.form(for: choices[index], in: $0) }) else { return }
        forms[index] = next
        let pick = picks
        let show = { [weak self] in
            guard let self, pick == picks else { return }
            select(index)
        }
        Task {
            await next.firstRead()
            show()
        }
        Task {
            try? await Task.sleep(for: Self.readLimit)
            show()
        }
    }

    /// Waits for what the card first shows: the form's list and what each project waits for.
    func firstRead() async {
        let reads = choices.indices.map { index in Task { await readWaits(of: index) } }
        await form.firstRead()
        for read in reads { await read.value }
    }

    /// Shows the project `store` of the list, when it is one.
    func select(_ store: ProjectStore) {
        guard let index = choices.firstIndex(where: { $0.store === store }) else { return }
        select(index)
    }

    /// The name of the entry shown; `nil` without a list.
    var shownName: String? {
        selected.map { choices[$0].name }
    }

    /// Shows the entry called `name`, when the list has one: the same project on another machine.
    func select(named name: String) {
        guard let index = choices.firstIndex(where: { $0.name == name }) else { return }
        select(index)
    }

    /// Counts the project shown as open until ``stopCounting()``, following the entry picked.
    func startCounting() {
        isCounting = true
        count(form.project)
    }

    func stopCounting() {
        isCounting = false
        count(nil)
    }

    private func count(_ project: ProjectStore?) {
        counted?.settings.openCount -= 1
        counted = project
        project?.settings.openCount += 1
    }

    /// Keeps the edits of every entry shown; one the repository's file took over from is shown instead.
    ///
    /// - Returns: False when an entry's edits could not be kept: the card shows it, and it says why.
    func save() -> Bool {
        for form in shownForms where !form.save() {
            if let index = forms.first(where: { $0.value === form })?.key { select(index) }
            return false
        }
        return true
    }

    // MARK: - The list

    /// `folder`, `setup` or `no setup` beside each entry, `waits` for a project with commands or lines
    /// waiting for the user; a project shown so far by what its Setup holds now.
    func mark(of index: Int) -> String {
        switch choices[index].kind {
        case .folder: "folder"
        case .project: waits[index] != nil ? "waits" : hasSetup(index) ? "setup" : "no setup"
        }
    }

    /// True when the project at `index` has a setup: what its form holds once shown, else what it saved.
    private func hasSetup(_ index: Int) -> Bool {
        guard case .project(let saved) = choices[index].kind else { return false }
        let setup = forms[index].map { !$0.setup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return setup ?? saved
    }

    /// The entries as the list offers them, the folder over a divider; `waits` in the colour of needs you.
    var options: [SettingsOption] {
        choices.indices.map { index in
            let mark = mark(of: index)
            return SettingsOption(
                id: String(index),
                label: choices[index].name,
                note: mark,
                noteColor: mark == "waits" ? Theme.Color.statusWaiting : nil,
                isSeparated: choices[index].kind == .folder
            )
        }
    }

    /// What Ask the agent sets up: `all projects` for the folder, else the project's name; `nil` without a list.
    var askTarget: String? {
        guard let selected else { return nil }
        return choices[selected].kind == .folder ? "all projects" : choices[selected].name
    }

    /// The projects of the folder with a setup, for the folder's line about whose setup runs; one that waits
    /// for the user is among them too.
    var projectsWithSetup: [(index: Int, name: String)] {
        choices.indices.compactMap { index in
            guard case .project = choices[index].kind, hasSetup(index) else { return nil }
            return (index, choices[index].name)
        }
    }

    // MARK: - What waits

    /// The projects that wait for the user, in the order of the list, for the folder's boxes; each with the
    /// edits of its waiting commands its item holds, which its box shows and its Allow saves.
    var waitingProjects: [WaitingProject] {
        choices.indices.compactMap { index in
            guard let waits = waits[index] else { return nil }
            let edited = waits.commands == nil ? [:] : forms[index]?.editedWaitingCommands ?? [:]
            return WaitingProject(index: index, name: choices[index].name, waits: waits, edited: edited)
        }
    }

    /// Reads again what the project at `index` waits for: its commands, and its lines git still sees.
    func readWaits(of index: Int) async {
        guard choices.indices.contains(index), case .project = choices[index].kind else { return }
        let store = choices[index].store
        let read = (waitReads[index] ?? 0) + 1
        waitReads[index] = read
        let sync = await store.settings.syncAwaitingAllow()
        let copy = await store.settings.copyAwaitingAllow()
        // Re-check after await: a later read has the last word.
        guard waitReads[index] == read else { return }
        let settings = store.settings.snapshot()
        let changed = settings.pending == nil ? ChangedScripts(settings) : nil
        show(ProjectWaits(commands: settings.pending, changedScripts: changed, sync: sync, copy: copy), of: index)
    }

    /// Shows `waits` as what the project at `index` waits for; the folder itself waits for nothing.
    func show(_ waits: ProjectWaits, of index: Int) {
        guard choices.indices.contains(index), case .project = choices[index].kind else { return }
        self.waits[index] = waits.isEmpty ? nil : waits
    }

    /// Allow of a project's box: its commands and lines, exactly as the box shows them.
    func allow(_ project: WaitingProject) {
        Task { await allowNow([project]) }
    }

    /// Allow all: each project in turn with what its box shows; one that fails keeps its box and its notice,
    /// the others stay allowed.
    func allowAll() {
        let projects = waitingProjects
        Task { await allowNow(projects) }
    }

    /// Allows `projects` in turn, each through its form when its item was shown, so the edits Allow saves
    /// stop being edits there.
    func allowNow(_ projects: [WaitingProject]) async {
        for project in projects where choices.indices.contains(project.index) {
            let commands = project.waits.commands?.commands
            let waits = project.waits
            if let changed = waits.changedScripts {
                await choices[project.index].store.settings.allowChangedScripts(shown: changed.commands)
            }
            if let form = forms[project.index] {
                await form.allow(commands: commands, sync: waits.sync, copy: waits.copy)
            } else {
                await choices[project.index].store.settings.allowWaitingSettings(
                    commands: commands,
                    sync: waits.sync,
                    copy: waits.copy
                )
            }
            await readWaits(of: project.index)
        }
    }

    /// Reads the form of the entry at `index` again after its settings changed on disk, when it was shown
    /// before and is not on screen: the sheet reads the form on screen again itself.
    func diskChanged(of index: Int) {
        guard let shown = forms[index], shown !== form else { return }
        shown.diskChanged()
    }
}

/// What a project of the folder waits for the user: the commands it would run and its lines git sees.
struct ProjectWaits: Hashable {
    /// The commands waiting for Allow; `nil` for none.
    var commands: WorkspaceCommandsAwaitingAllow?
    /// The commands allowed before their scripts changed, which wait for Allow again; `nil` for none, and while
    /// ``commands`` wait: their Allow comes first.
    var changedScripts: ChangedScripts?
    /// The synced lines an agent saved that git still sees (``WorkspaceSettingsState/syncAwaitingAllow()``).
    var sync: [String] = []
    /// The copied lines an agent saved whose files git still sees, with those files
    /// (``WorkspaceSettingsState/copyAwaitingAllow()``).
    var copy: [CopyLinePaths] = []

    var isEmpty: Bool { commands == nil && changedScripts == nil && sync.isEmpty && copy.isEmpty }

    /// The files of ``copy`` in its order, each once: two lines may find the same file.
    var copiedPaths: [String] {
        var seen = Set<String>()
        return copy.flatMap(\.paths).filter { seen.insert($0).inserted }
    }
}

/// Commands the user allowed whose files of `.drakkar/workspace/` changed since: they run only once allowed again.
struct ChangedScripts: Hashable {
    /// The commands as they run now, with the fingerprints Allow approves (``WorkspaceSettingsSnapshot/approvable``).
    var commands: WorkspaceCommands
    /// The files changed since the user allowed the commands.
    var files: [String]

    /// The changed scripts of `settings`, as the project's own box shows them; `nil` when none changed.
    init?(_ settings: WorkspaceSettingsSnapshot) {
        guard let commands = settings.approvable, !settings.changedScripts.isEmpty else { return nil }
        self.commands = commands
        files = settings.changedScripts
    }
}

/// A box on the folder's item: a project that waits for the user.
struct WaitingProject: Hashable {
    /// The project's entry in the list.
    var index: Int
    var name: String
    var waits: ProjectWaits
    /// The text of each waiting command the user edited in its item without Done: the box shows it, and
    /// Allow saves it as theirs.
    var edited: [PendingWorkspaceCommands.Command: String] = [:]
}
