import DrakkarState
import Observation

/// Whose settings Workspace settings show, and the edits kept while the card is open.
///
/// In the window of a folder of several repositories the card lists the folder and its projects over the
/// form (``ProjectStore/workspaceSettingsChoices``); each one picked keeps its form, edits and all, until Done
/// or Cancel. While the card is open, the project shown is counted in its
/// ``ProjectStore/workspaceSettingsOpenCount``, and only it: an agent's save to another one shows a notice.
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
    /// The project counted as open while the card is.
    @ObservationIgnored private weak var counted: ProjectStore?
    @ObservationIgnored private var isCounting = false
    /// The folder whose window the card is over.
    @ObservationIgnored private weak var root: ProjectStore?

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
        guard choices.indices.contains(index), index != selected else { return }
        guard let next = forms[index] ?? root.map({ Self.form(for: choices[index], in: $0) }) else { return }
        forms[index] = next
        selected = index
        form = next
        if isCounting { count(next.project) }
    }

    /// Shows the project `store` of the list, when it is one.
    func select(_ store: ProjectStore) {
        guard let index = choices.firstIndex(where: { $0.store === store }) else { return }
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
        counted?.workspaceSettingsOpenCount -= 1
        counted = project
        project?.workspaceSettingsOpenCount += 1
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

    /// `folder`, `setup` or `no setup` beside each entry; a project shown so far by what its Setup holds now.
    func mark(of index: Int) -> String {
        switch choices[index].kind {
        case .folder: return "folder"
        case .project(let hasSetup):
            let setup = forms[index].map { !$0.setup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return (setup ?? hasSetup) ? "setup" : "no setup"
        }
    }

    /// The entries as the list offers them, the folder over a divider.
    var options: [SettingsOption] {
        choices.indices.map { index in
            SettingsOption(
                id: String(index),
                label: choices[index].name,
                note: mark(of: index),
                isSeparated: choices[index].kind == .folder
            )
        }
    }

    /// What Ask claude sets up: `all projects` for the folder, else the project's name; `nil` without a list.
    var askTarget: String? {
        guard let selected else { return nil }
        return choices[selected].kind == .folder ? "all projects" : choices[selected].name
    }

    /// The projects of the folder with a setup, for the folder's line about whose setup runs.
    var projectsWithSetup: [(index: Int, name: String)] {
        choices.indices.compactMap { index in
            guard case .project = choices[index].kind, mark(of: index) == "setup" else { return nil }
            return (index, choices[index].name)
        }
    }
}
