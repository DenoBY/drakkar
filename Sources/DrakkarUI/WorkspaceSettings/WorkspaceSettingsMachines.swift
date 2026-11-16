import DrakkarModel
import DrakkarState
import Observation

/// A machine the project lives on, as the Machine select of Workspace settings offers it.
package struct WorkspaceSettingsMachine {
    /// `This Mac` or the server's name.
    package var name: String
    package var isThisMac: Bool
    /// The store of the project's place there: the folder's own for a folder of several repositories.
    package var store: ProjectStore

    package init(name: String, isThisMac: Bool, store: ProjectStore) {
        self.name = name
        self.isThisMac = isThisMac
        self.store = store
    }

    var icon: Icon { isThisMac ? .mac : .server }

    /// The machine as a sentence names it: `this Mac`, `dev-1`.
    var inSentence: String { isThisMac ? "this Mac" : name }
}

/// The machine whose settings Workspace settings show, and the settings of each machine shown so far.
///
/// Setup, full setup, teardown and their Allow are each machine's own; the copy list is one for all: the form
/// edited last holds it, every form of the project shown takes it, and Done saves it on each machine shown, so none
/// saves an older one; the replica of the shared settings brings it to the others. A project on two machines or
/// more splits the card: the Machine select heads the part of the machine shown, on the machine the card was
/// opened from, and the part of all machines says under each line of the list the machines that lack it, with
/// Send. Each machine picked keeps its projects and their edits until Done or Cancel, as the project list of a
/// folder does (``WorkspaceSettingsSelection``).
@Observable
final class WorkspaceSettingsMachines {
    /// The machines of the project's places, this Mac first; empty when the card does not know them.
    let machines: [WorkspaceSettingsMachine]
    /// The machine shown; `nil` without machines.
    private(set) var selected: Int?
    /// The projects of the machine shown and the form on screen.
    private(set) var selection: WorkspaceSettingsSelection
    /// The open list, as `SettingsSelect` wants it.
    var isMenuOpen = false
    /// The selections of the machines shown so far, by machine.
    @ObservationIgnored private var selections: [Int: WorkspaceSettingsSelection] = [:]
    /// Whether the machine named so answers now; one that does not cannot be picked.
    @ObservationIgnored var isReachable: (String) -> Bool = { _ in true }
    /// Told when another machine's selection comes on screen.
    @ObservationIgnored var onShow: ((WorkspaceSettingsSelection) -> Void)?
    @ObservationIgnored private var isCounting = false
    /// Counts the machines picked: a machine still being read gives way to a later pick.
    @ObservationIgnored private var picks = 0
    /// What each machine that answered finds for the lines of the copy list shown, by machine, as last read
    /// (``readCopyPresence()``); a machine that is offline or did not answer has none.
    var found: [Int: [String: CopyMatch]] = [:]
    /// What any machine that answered has of the copy list of the entry shown, as last read: every form of it shows
    /// the same lines (``WorkspaceSettingsForm/elsewhere``).
    @ObservationIgnored var presence = CopyListPresence()
    /// Counts the reads of ``found``: only the latest one is kept.
    @ObservationIgnored var presenceReads = 0
    /// The entry shown and the lines ``found`` was last read for.
    @ObservationIgnored var presenceKey: [String] = []
    /// Send under a line of the copy list, with its question while it waits for the user.
    let sender = FileSender(origin: "Workspace settings")

    /// Shows `project` on its machine among `machines`; alone when none of them is its place.
    init(project: ProjectStore, machines: [WorkspaceSettingsMachine]) {
        let selection = WorkspaceSettingsSelection(project: project)
        let root = project.owner ?? project
        let index = machines.firstIndex { $0.store === root }
        self.machines = index == nil ? [] : machines
        self.selection = selection
        selected = index
        if let index { selections[index] = selection }
        follow(selection)
    }

    /// Whether the card shows the Machine select: the project lives on two machines or more.
    var showsMachines: Bool { machines.count > 1 }

    /// The machine shown; `nil` when the card does not know it.
    var machine: WorkspaceSettingsMachine? {
        selected.map { machines[$0] }
    }

    /// The form on screen.
    var form: WorkspaceSettingsForm { selection.form }

    /// The selection of every machine shown so far, the one on screen first.
    private var shownSelections: [(index: Int?, selection: WorkspaceSettingsSelection)] {
        [(selected, selection)]
            + selections.sorted { $0.key < $1.key }.filter { $0.value !== selection }.map { ($0.key, $0.value) }
    }

    /// The form of every project shown so far on every machine.
    var shownForms: [WorkspaceSettingsForm] {
        shownSelections.flatMap(\.selection.shownForms)
    }

    /// The machines as the list offers them: a machine that does not answer is grey, `offline`, and not picked.
    var options: [SettingsOption] {
        machines.indices.map { index in
            let machine = machines[index]
            let reachable = isReachable(machine.name)
            return SettingsOption(
                id: String(index),
                label: machine.name,
                note: reachable ? nil : "offline",
                noteColor: reachable ? nil : Theme.Color.textDisabled,
                isEnabled: reachable,
                icon: machine.icon
            )
        }
    }

    /// Shows the machine at `index` with the project shown now, when it has it, with the edits it had when the
    /// card last showed it.
    func select(_ index: Int) {
        picks += 1
        guard let next = selection(for: index) else { return }
        show(next, at: index)
    }

    /// Shows the machine at `index` once its form has read, so the card changes height once; after
    /// ``WorkspaceSettingsSelection/readLimit`` at the latest.
    func selectOnceRead(_ index: Int) {
        picks += 1
        guard let next = selection(for: index) else { return }
        let pick = picks
        let show = { [weak self] in
            guard let self, pick == picks else { return }
            self.show(next, at: index)
        }
        Task {
            await next.firstRead()
            show()
        }
        Task {
            try? await Task.sleep(for: WorkspaceSettingsSelection.readLimit)
            show()
        }
    }

    /// The store of the entry shown, on the machine at `index`: the project of the same name in its folder; `nil`
    /// when it has none.
    func store(on index: Int) -> ProjectStore? {
        guard machines.indices.contains(index) else { return nil }
        if index == selected { return form.project }
        let root = machines[index].store
        guard let name = selection.shownName else { return root }
        return root.workspaceSettingsChoices.first { $0.name == name }?.store
    }

    /// The selection of the machine at `index`, showing the project shown now when it has it; `nil` for the
    /// machine shown and one that does not answer.
    private func selection(for index: Int) -> WorkspaceSettingsSelection? {
        guard machines.indices.contains(index), index != selected, isReachable(machines[index].name) else {
            return nil
        }
        let next = selections[index] ?? WorkspaceSettingsSelection(project: machines[index].store)
        if selections[index] == nil { follow(next) }
        selections[index] = next
        if let name = selection.shownName { next.select(named: name) }
        // Before its first read ends, so its lines take the places they have on the machine shown.
        next.form.elsewhere = presence
        return next
    }

    private func show(_ next: WorkspaceSettingsSelection, at index: Int) {
        guard index != selected else { return }
        // The copy list is one for every machine: an edit made on another shows on this one, and so do the lines
        // another machine has.
        next.form.elsewhere = presence
        takeLatestCopyList(into: next.form)
        if isCounting {
            selection.stopCounting()
            next.startCounting()
        }
        selected = index
        selection = next
        onShow?(next)
    }

    /// Counts the project shown as open until ``stopCounting()``, following the machine and the entry picked.
    func startCounting() {
        isCounting = true
        selection.startCounting()
    }

    func stopCounting() {
        isCounting = false
        selection.stopCounting()
    }

    /// Keeps the edits of every project shown on every machine; one the repository's file took over from is
    /// shown instead.
    ///
    /// - Returns: False when a project's edits could not be kept: the card shows it, and it says why.
    func save() -> Bool {
        // A form left with an older list would save it over the latest one.
        for form in shownForms { takeLatestCopyList(into: form) }
        for (index, selection) in shownSelections where !selection.save() {
            if let index { show(selection, at: index) }
            return false
        }
        return true
    }

    /// Gives `form` the copy list of its project as last edited on any machine shown.
    private func takeLatestCopyList(into form: WorkspaceSettingsForm) {
        let latest = shownForms.filter { form.sharesCopyList(with: $0) }.max { $0.copyListEdit < $1.copyListEdit }
        if let latest { form.takeCopyList(from: latest) }
    }

    /// Lets the forms `selection` shows as it picks a project of its folder take the list edited on another machine.
    private func follow(_ selection: WorkspaceSettingsSelection) {
        selection.onShow = { [weak self] form in self?.takeLatestCopyList(into: form) }
    }
}
