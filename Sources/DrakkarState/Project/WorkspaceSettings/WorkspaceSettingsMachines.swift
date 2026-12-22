import DrakkarModel
import Observation

/// A machine the project lives on, as the Machine select of Workspace settings offers it.
package struct WorkspaceSettingsMachine {
    /// `This Mac` or the server's name.
    package var name: String
    package var isThisMac: Bool
    /// The store of the project's place there: the folder's own for a folder of several repositories.
    package var store: ProjectStore
    // swiftlint:disable:previous whole_store_carried - carries the project's store on a machine

    package init(name: String, isThisMac: Bool, store: ProjectStore) {
        self.name = name
        self.isThisMac = isThisMac
        self.store = store
    }

    /// The machine as a sentence names it: `this Mac`, `dev-1`.
    package var inSentence: String { isThisMac ? "this Mac" : name }
}

/// Hears when the selection of another machine of Workspace settings comes on screen.
package protocol WorkspaceSettingsMachinesDelegate: AnyObject {
    func machines(_ machines: WorkspaceSettingsMachines, shows selection: WorkspaceSettingsSelection)
}

/// The machine whose settings Workspace settings show, and the settings of each machine shown so far.
///
/// Setup, full setup, teardown, their Allow and the machine's own copy list are each machine's own; the shared lines
/// are one for all: the form edited last holds them, every form of the project shown takes them, and Done saves them
/// on each machine, so none saves older ones. A project on two machines or more shows the Machine select in the
/// card's title, on the machine the card was opened from, and the files in two groups: On every machine, each line
/// saying where it stands across the machines (``SharedFilesRunner``), and Only on the machine shown. Each machine
/// picked keeps its projects and their edits until Done or Cancel, as the project list of a folder does
/// (``WorkspaceSettingsSelection``).
@Observable
package final class WorkspaceSettingsMachines {
    /// The machines of the project's places, this Mac first; empty when the card does not know them.
    package let machines: [WorkspaceSettingsMachine]
    /// The machine shown; `nil` without machines.
    package private(set) var selected: Int?
    /// The projects of the machine shown and the form on screen.
    package private(set) var selection: WorkspaceSettingsSelection
    /// The open list, as `SettingsSelect` wants it.
    package var isMenuOpen = false
    /// The selections of the machines shown so far, by machine.
    @ObservationIgnored private var selections: [Int: WorkspaceSettingsSelection] = [:]
    /// Whether the machine named so answers now; one that does not cannot be picked.
    @ObservationIgnored package let isReachable: (String) -> Bool
    /// Told when another machine's selection comes on screen.
    @ObservationIgnored package weak var delegate: (any WorkspaceSettingsMachinesDelegate)?
    /// True while the card is open: from ``startCounting()`` until ``stopCounting()``.
    @ObservationIgnored private(set) var isCounting = false
    /// Counts the machines picked: a machine still being read gives way to a later pick.
    @ObservationIgnored private var picks = 0
    /// The question of Share with all machines or of Choose on screen, while it waits for the user.
    package var pendingQuestion: ShareQuestion?
    /// The questions of Share of the folders Share parts of `.claude/` picked that differ on the machines, each asked
    /// once the one before is answered.
    @ObservationIgnored package var queuedQuestions: [ShareQuestion] = []
    /// Share parts of `.claude/` on screen, while it waits for the user.
    package var pendingParts: SharePartsQuestion?
    /// What lies directly in each agent's settings folder on each machine that answered, by folder, as last read
    /// (``readParts()``): by name, true for a folder.
    package var foundParts: [(machine: String, folders: [String: [String: Bool]])] = []
    /// Counts the reads of ``foundParts``: only the latest one is kept.
    @ObservationIgnored package var partsReads = 0
    /// The machine whose version each line shared on this card keeps, by the line's normalized path: the answers to
    /// the question of Share with all machines, handed to the runner on Done.
    @ObservationIgnored package var chosenVersions: [String: String] = [:]
    /// Send of a line of a machine's own list, with its question while it waits for the user.
    package let sender = FileSender(origin: "Workspace settings")
    /// Orders the edits of the copy list in every form of the sheet: the one edited last holds the shared lines.
    @ObservationIgnored private let edits: CopyListEditClock

    /// Shows `project` on its machine among `machines`; alone when none of them is its place.
    ///
    /// - Parameters:
    ///   - project: The project shown first.
    ///   - machines: The machines the project lives on, the store of `project`'s among them.
    ///   - isReachable: Whether the machine named so answers now.
    package init(
        project: ProjectStore,
        machines: [WorkspaceSettingsMachine],
        isReachable: @escaping (String) -> Bool = { _ in true }
    ) {
        self.isReachable = isReachable
        let edits = CopyListEditClock()
        self.edits = edits
        let selection = WorkspaceSettingsSelection(project: project, edits: edits)
        let root = project.owner ?? project
        let index = machines.firstIndex { $0.store === root }
        self.machines = index == nil ? [] : machines
        self.selection = selection
        selected = index
        if let index { selections[index] = selection }
        follow(selection)
        Task { [weak self] in await self?.readParts() }
    }

    /// Whether the card shows the Machine select: the project lives on two machines or more.
    package var showsMachines: Bool { machines.count > 1 }

    /// The machine shown; `nil` when the card does not know it.
    package var machine: WorkspaceSettingsMachine? {
        selected.map { machines[$0] }
    }

    /// The form on screen.
    package var form: WorkspaceSettingsForm { selection.form }

    package var shownStore: ProjectStore? { selection.shownStore }

    /// The selection of every machine shown so far, the one on screen first.
    private var shownSelections: [(index: Int?, selection: WorkspaceSettingsSelection)] {
        [(selected, selection)]
            + selections.sorted { $0.key < $1.key }.filter { $0.value !== selection }.map { ($0.key, $0.value) }
    }

    /// The form of every project shown so far on every machine.
    package var shownForms: [WorkspaceSettingsForm] {
        shownSelections.flatMap(\.selection.shownForms)
    }

    /// True when a form of any project shown on any machine has edits Done would keep.
    package var hasEdits: Bool {
        shownForms.contains(where: \.hasEdits)
    }

    /// Shows the machine at `index` with the project shown now, when it has it, with the edits it had when the
    /// card last showed it.
    package func select(_ index: Int) {
        picks += 1
        guard let next = selection(for: index) else { return }
        show(next, at: index)
    }

    /// Shows the machine at `index` once its form has read, so the card changes height once; after
    /// ``WorkspaceSettingsSelection/readLimit`` at the latest.
    package func selectOnceRead(_ index: Int) {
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
    package func store(on index: Int) -> ProjectStore? {
        guard machines.indices.contains(index) else { return nil }
        if index == selected { return shownStore }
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
        let next = selections[index] ?? WorkspaceSettingsSelection(project: machines[index].store, edits: edits)
        if selections[index] == nil { follow(next) }
        selections[index] = next
        if let name = selection.shownName { next.select(named: name) }
        return next
    }

    private func show(_ next: WorkspaceSettingsSelection, at index: Int) {
        guard index != selected else { return }
        // The shared lines are one for every machine: an edit made on another shows on this one.
        takeLatestCopyList(into: next.form)
        if isCounting {
            selection.stopCounting()
            next.startCounting()
        }
        selected = index
        selection = next
        delegate?.machines(self, shows: next)
        Task { await readParts() }
    }

    /// Counts the project shown as open until ``stopCounting()``, following the machine and the entry picked.
    package func startCounting() {
        isCounting = true
        selection.startCounting()
    }

    package func stopCounting() {
        isCounting = false
        selection.stopCounting()
    }

    /// Keeps the edits of every project shown on every machine; one the repository's file took over from is
    /// shown instead.
    ///
    /// - Returns: False when a project's edits could not be kept: the card shows it, and it says why.
    package func save() -> Bool {
        // A form left with older shared lines would save them over the latest ones.
        for form in shownForms { takeLatestCopyList(into: form) }
        let edited = shownForms.filter(\.isSharedListEdited).max { $0.copyListEdit < $1.copyListEdit }
        for (index, selection) in shownSelections where !selection.save() {
            if let index { show(selection, at: index) }
            return false
        }
        if let edited { saveShared(edited.sharedList, of: edited) }
        applyChosenVersions()
        return true
    }

    /// Keeps `shared`, edited on `form`, on the machines the card never showed: each drops the lines of its own list
    /// that are shared now, as the replica of the shared settings would bring only the lines.
    private func saveShared(_ shared: SharedCopyList, of form: WorkspaceSettingsForm) {
        let saved = Set(shownForms.compactMap { $0.settings.map(ObjectIdentifier.init) })
        for index in machines.indices where isReachable(machines[index].name) {
            guard let store = store(on: index), !saved.contains(ObjectIdentifier(store.settings)) else { continue }
            store.settings.saveSharedCopyList(shared)
        }
    }

    /// Gives `form` the copy list of its project as last edited on any machine shown.
    private func takeLatestCopyList(into form: WorkspaceSettingsForm) {
        let latest = shownForms.filter { form.sharesCopyList(with: $0) }.max { $0.copyListEdit < $1.copyListEdit }
        if let latest { form.takeCopyList(from: latest) }
    }

    /// Lets the forms `selection` shows as it picks a project of its folder take the list edited on another machine.
    private func follow(_ selection: WorkspaceSettingsSelection) {
        selection.delegate = self
    }
}

extension WorkspaceSettingsMachines: WorkspaceSettingsSelectionDelegate {
    package func selection(_ selection: WorkspaceSettingsSelection, shows form: WorkspaceSettingsForm) {
        takeLatestCopyList(into: form)
    }
}
