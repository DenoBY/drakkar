import DrakkarCore
import DrakkarState
import Foundation
import Observation

/// What the tree of Settings › Automations has selected.
package enum AutomationSelection: Hashable, Sendable {
    case automation(slug: String)
    case skill(slug: String, name: String)

    /// The folder of the automation it is in.
    package var slug: String {
        switch self {
        case .automation(let slug), .skill(let slug, _): slug
        }
    }

    /// The skill's name, `nil` for an automation.
    package var skill: String? {
        if case .skill(_, let name) = self { return name }
        return nil
    }
}

/// The three sections of an automation's panel.
package enum AutomationSection: String, CaseIterable, Sendable {
    case general, tools, runs

    var title: String {
        switch self {
        case .general: "General"
        case .tools: "Tools"
        case .runs: "Runs"
        }
    }
}

/// A file being named in its row of the tree: a new one, or one renamed.
package struct AutomationFileNaming: Equatable, Identifiable {
    package let id = UUID()
    /// The automation's folder.
    package var slug: String
    /// The skill it goes in, `nil` for the automation itself.
    package var skill: String?
    /// The folder the name is typed from, by its path in the skill or the automation; empty for the root.
    package var folder: String
    /// The file renamed, by its path in the skill or the automation; `nil` for a new one.
    package var path: String?
    /// The name as typed; a `/` in it makes folders.
    package var name: String
    /// Why the place can't take the name given last; it goes as the name changes.
    package var problem: String?

    package init(
        slug: String,
        skill: String?,
        folder: String = "",
        path: String?,
        name: String,
        problem: String? = nil
    ) {
        self.slug = slug
        self.skill = skill
        self.folder = folder
        self.path = path
        self.name = name
        self.problem = problem
    }
}

/// A menu opened at the pointer over a row.
struct AutomationContextMenu: Equatable {
    enum Target: Equatable {
        case automation
        case skill(String)
        /// A folder of files by its path in the automation's folder.
        case folder(String)
        /// A file by its path in the automation's folder.
        case file(String)
        /// A finished run in Runs.
        case run(UUID)
    }

    /// The automation the row belongs to: a right click on a folder selects nothing.
    var slug: String
    var target: Target
    var point: CGPoint
}

/// What the right side of Settings › Automations shows, to tell after an `await` whether another row was picked.
struct AutomationShown: Equatable {
    var selection: AutomationSelection?
    var openFile: String?
}

/// What Settings › Automations keeps while the window lives: the selection, the file open, the sizes, and what it
/// read of the folders.
@Observable
package final class AutomationsPageState {
    package static let defaultTreeWidth: Double = 300
    /// The menu at the pointer, by ``SettingsModel/openMenu``.
    static let contextMenuID = "automations.ctx"
    static let modeMenuID = "automations.mode"

    package var selection: AutomationSelection?
    package var section = AutomationSection.general
    /// The file shown instead of the settings of what is selected, by its path in the skill or the automation.
    package private(set) var openFile: String?
    /// The rows that show what they hold: an automation by its folder, a skill by `folder/skill`.
    package var expanded: Set<String> = []
    /// The folders of files that don't show what they hold, by ``textKey(_:_:)``; a folder not here does.
    package var collapsedFolders: Set<String> = []
    package var treeWidth = AutomationsPageState.defaultTreeWidth
    package var naming: AutomationFileNaming?
    /// True once: the shown name takes the focus, as Rename and `+ Add` ask.
    package var focusesName = false
    /// The run open in Runs, `nil` for the list.
    package var openRun: UUID?
    /// Why the last change failed, in the panel's head.
    package var problem: String?
    var contextMenu: AutomationContextMenu?
    /// The modes picked in the file editor, by ``textKey(_:_:)``.
    package let editorModes = SettingsEditorModes()
    /// The files of each automation, by its folder.
    package private(set) var files: [String: [AutomationFileRow]] = [:]
    /// The bytes of the files read, by `folder/path`.
    package private(set) var texts: [String: Data] = [:]
    /// Why a file could not be read, by `folder/path`.
    package private(set) var unreadable: [String: String] = [:]
    /// Each automation's records, newest first.
    package private(set) var runs: [UUID: [AutomationRun]] = [:]

    var shown: AutomationShown { AutomationShown(selection: selection, openFile: openFile) }

    /// True while a file is shown instead of the settings of what is selected.
    package var isFileRowLit: Bool { openFile != nil }

    package init() {}

    // MARK: - Selecting

    /// Selects an automation: its settings show, from `General`.
    package func select(slug: String) {
        selection = .automation(slug: slug)
        section = .general
        openFile = nil
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Selects a skill: its settings show.
    package func select(skill name: String, in slug: String) {
        selection = .skill(slug: slug, name: name)
        openFile = nil
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Opens a file of the automation in place of its settings.
    package func open(file path: String, in slug: String) {
        selection = .automation(slug: slug)
        openFile = path
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Opens a file of a skill by its path in the skill.
    package func open(file path: String, ofSkill name: String, in slug: String) {
        selection = .skill(slug: slug, name: name)
        openFile = path
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Selects an automation's row as its menu opens: already selected, it keeps what it shows, a section, a run or a
    /// file of it; only a click goes back to `General`.
    func selectForMenu(slug: String) {
        if selection != .automation(slug: slug) { select(slug: slug) }
    }

    /// Selects a skill's row as its menu opens: already selected, it keeps what it shows, a file of it too.
    func selectForMenu(skill name: String, in slug: String) {
        if selection != .skill(slug: slug, name: name) { select(skill: name, in: slug) }
    }

    /// Opens the file a link in a preview names, as a click on its row does.
    ///
    /// A link in an automation's file goes by the file's path in the folder, and to a file of a skill by selecting
    /// the skill; a link in a skill's file goes by the path in the skill and stays in it. While a name is being
    /// typed the links wait for it.
    ///
    /// - Parameters:
    ///   - path: The target, from the root of the file the link is in.
    ///   - skill: The skill of that file, `nil` for the automation's.
    ///   - slug: The automation's folder.
    /// - Returns: False when nothing opened: no such file there, or a name being typed.
    @discardableResult
    func openLinkedFile(_ path: String, fromSkill skill: String?, in slug: String) -> Bool {
        guard naming == nil, let rows = files[slug] else { return false }
        if let skill {
            guard AutomationsPage.skillFiles(skill, in: rows).contains(where: { $0.path == path }) else { return false }
            open(file: path, ofSkill: skill, in: slug)
            return true
        }
        if AutomationsPage.ownRows(in: rows).contains(where: { $0.path == path }) {
            open(file: path, in: slug)
            return true
        }
        guard rows.contains(where: { $0.path == path }), let target = AutomationsPage.skillFile(at: path) else {
            return false
        }
        // Its row stays in sight in the tree.
        expanded.insert(slug)
        expanded.insert(Self.skillKey(slug, target.skill))
        open(file: target.path, ofSkill: target.skill, in: slug)
        return true
    }

    /// Shows what another part of the app asks to show.
    package func show(_ request: AutomationShowRequest, in automations: AutomationsStore) {
        guard let slug = automations.entry(id: request.automation)?.slug else { return }
        select(slug: slug)
        expanded.insert(slug)
        switch request.page {
        case .general:
            section = .general
        case .tools:
            section = .tools
        case .runs(let run):
            section = .runs
            // A run under way is the first row of the list, with its live output.
            openRun = automations.running.contains { $0.id == run } ? nil : run
        }
    }

    /// Selects a row when nothing is, and leaves a row that is gone; a first selected row shows its files.
    package func settle(on entries: [AutomationEntry]) {
        if let selection, entries.contains(where: { $0.slug == selection.slug }) { return }
        selection = entries.first.map { .automation(slug: $0.slug) }
        openFile = nil
        naming = nil
        openRun = nil
        if let slug = selection?.slug { expanded.insert(slug) }
    }

    /// Whether a row shows what it holds.
    package func toggle(_ key: String) {
        if expanded.remove(key) == nil { expanded.insert(key) }
    }

    /// Whether the folder at `path` in the automation's folder hides what it holds.
    package func isCollapsed(folder path: String, in slug: String) -> Bool {
        collapsedFolders.contains(Self.textKey(slug, path))
    }

    /// Shows or hides what the folder at `path` in the automation's folder holds; what is open and shown stays.
    package func toggle(folder path: String, in slug: String) {
        collapsedFolders.formSymmetricDifference([Self.textKey(slug, path)])
    }

    /// Shows the rows down to `folder`: the automation's, the skill's and each folder on the way.
    ///
    /// - Parameters:
    ///   - folder: The folder by its path in the skill or the automation; empty for the root.
    ///   - skill: The skill it lies in, `nil` for the automation's own.
    ///   - slug: The automation's folder.
    func showRows(downTo folder: String, skill: String?, in slug: String) {
        expanded.insert(slug)
        if let skill { expanded.insert(Self.skillKey(slug, skill)) }
        let way = folder.isEmpty ? [] : [folder] + FolderTreeNode.folders(above: folder)
        for path in way {
            collapsedFolders.remove(Self.textKey(slug, AutomationsPage.pathInFolder(path, skill: skill)))
        }
    }

    /// The rows that show of `tree`, a tree of the automation's own files or of the files of `skill`.
    func shownRows(of tree: [FolderTreeNode], skill: String?, in slug: String) -> [FolderTreeRow] {
        FolderTreeNode.rows(of: tree) { isCollapsed(folder: AutomationsPage.pathInFolder($0, skill: skill), in: slug) }
    }

    // MARK: - What is lit

    /// The file the tree lights, by its path in the automation's folder; `nil` while no file of `slug` is open.
    func litFile(in slug: String) -> String? {
        guard let openFile, let selection, selection.slug == slug else { return nil }
        return AutomationsPage.pathInFolder(openFile, skill: selection.skill)
    }

    /// Whether the folder at `path` stands in for the file `lit`: collapsed, with that file in it.
    func isFolderLit(_ path: String, in slug: String, lit: String?) -> Bool {
        guard let lit, lit.hasPrefix("\(path)/") else { return false }
        return isCollapsed(folder: path, in: slug)
    }

    /// Whether an automation's row is lit: its settings show, or a file of it is open while it is collapsed.
    func isAutomationLit(_ slug: String) -> Bool {
        guard isFileRowLit else { return selection == .automation(slug: slug) }
        return selection?.slug == slug && !expanded.contains(slug)
    }

    /// Whether a skill's row is lit: its settings show, or a file of it is open while it is collapsed.
    func isSkillLit(_ name: String, in slug: String) -> Bool {
        guard selection == .skill(slug: slug, name: name) else { return false }
        return !isFileRowLit || !expanded.contains(Self.skillKey(slug, name))
    }

    /// The row ⌫ deletes: the skill whose settings show while its row is in the tree, or the open file while its own
    /// row holds the light.
    ///
    /// A collapsed row lit in the file's place deletes nothing: a folder has no Delete, an automation none under ⌫, and
    /// a skill would take all its files for the one shown; `Delete` in its menu does it.
    var rowToDelete: AutomationContextMenu.Target? {
        guard let selection else { return nil }
        guard let openFile else {
            // Under a collapsed automation the skill's row is out of sight: ⌫ would take what no row shows.
            return expanded.contains(selection.slug) ? selection.skill.map { .skill($0) } : nil
        }
        let path = AutomationsPage.pathInFolder(openFile, skill: selection.skill)
        return isOpenFileRowShown && !AutomationsPage.isFixedFile(path) ? .file(path) : nil
    }

    /// The row ⌫ deletes while the menu at the pointer is open: an open menu is about its own row, which a right click
    /// on the selected row may leave unlit.
    var rowToDeleteUnderMenu: AutomationContextMenu.Target? {
        contextMenu?.target == rowToDelete ? rowToDelete : nil
    }

    /// Whether the open file has its row in the tree, with no collapsed row above it.
    private var isOpenFileRowShown: Bool {
        guard let selection, let openFile, expanded.contains(selection.slug) else { return false }
        if let skill = selection.skill, !expanded.contains(Self.skillKey(selection.slug, skill)) { return false }
        return FolderTreeNode.folders(above: openFile).allSatisfy {
            !isCollapsed(folder: AutomationsPage.pathInFolder($0, skill: selection.skill), in: selection.slug)
        }
    }

    /// The key of a skill among ``expanded``.
    package static func skillKey(_ slug: String, _ name: String) -> String {
        "\(slug)/\(name)"
    }

    /// Sets the tree's width, kept within what Flows allows.
    func resizeTree(to width: Double) {
        treeWidth = min(max(width, FlowsPageState.treeWidths.lowerBound), FlowsPageState.treeWidths.upperBound)
    }

    // MARK: - Naming

    /// Starts naming a file in its row of the tree, which comes into sight.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - skill: The skill it goes in, `nil` for the automation's own.
    ///   - folder: Where a new file goes, by its path in the skill or the automation.
    ///   - path: The file renamed, by its path in the skill or the automation; `nil` for a new one.
    package func startNaming(in slug: String, skill: String?, folder: String = "", path: String? = nil) {
        let place = path.map(FolderTreeNode.folder(of:)) ?? folder
        showRows(downTo: place, skill: skill, in: slug)
        naming = AutomationFileNaming(
            slug: slug,
            skill: skill,
            folder: place,
            path: path,
            name: path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? ""
        )
    }

    /// The name changes as it is typed; the reason of the last refusal goes.
    ///
    /// The field passes its text again as it ends editing: the same text keeps the reason.
    package func typeName(_ name: String) {
        guard naming?.name != name else { return }
        naming?.name = name
        naming?.problem = nil
    }

    // MARK: - What was read

    /// Keeps the files of an automation; what is shown of them and is gone gives way to the settings of its parent.
    ///
    /// The rule stands here and not in Delete, as a file may go from outside the page too.
    package func keep(files rows: [AutomationFileRow], of slug: String) {
        if files[slug] != rows { files[slug] = rows }
        guard let selection, selection.slug == slug else { return }
        if let skill = selection.skill, !AutomationsPage.skills(in: rows).contains(skill) {
            select(slug: slug)
            return
        }
        guard let openFile else { return }
        let path = AutomationsPage.pathInFolder(openFile, skill: selection.skill)
        if !rows.contains(where: { $0.path == path }) {
            self.openFile = nil
            section = .general
        }
    }

    /// Keeps what a file holds.
    package func keep(text: Data, at key: String) {
        unreadable[key] = nil
        if texts[key] != text { texts[key] = text }
    }

    /// Keeps why a file could not be read.
    package func keep(unreadable reason: String, at key: String) {
        texts[key] = nil
        unreadable[key] = reason
    }

    /// Keeps the records of an automation.
    package func keep(runs records: [AutomationRun], of id: UUID) {
        if runs[id] != records { runs[id] = records }
    }

    /// Forgets the folders that are gone.
    package func forget(except slugs: Set<String>) {
        for slug in files.keys where !slugs.contains(slug) { files[slug] = nil }
    }

    /// The key of a file among ``texts``.
    package static func textKey(_ slug: String, _ path: String) -> String {
        "\(slug)/\(path)"
    }
}
