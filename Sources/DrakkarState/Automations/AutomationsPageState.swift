import DrakkarCore
import DrakkarModel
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

    package var title: String {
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

/// A row of Settings › Automations that a menu or ⌫ acts on.
package enum AutomationRowTarget: Hashable, Sendable {
    case automation
    case skill(String)
    /// A folder of files by its path in the automation's folder.
    case folder(String)
    /// A file by its path in the automation's folder.
    case file(String)
    /// A finished run in Runs.
    case run(UUID)
}

/// What the right side of Settings › Automations shows, to tell after an `await` whether another row was picked.
package struct AutomationShown: Equatable {
    package var selection: AutomationSelection?
    package var openFile: String?

    package init(selection: AutomationSelection?, openFile: String?) {
        self.selection = selection
        self.openFile = openFile
    }
}

/// A row of the tree of Settings › Automations, by what the tree draws and the keys walk: group heads and `+ Add` are
/// not among them.
package struct AutomationTreeRow: Hashable {
    package enum Item: Hashable {
        case automation
        case skill(String)
        /// A file or folder of the skill named, `nil` for the automation's own.
        case file(FolderTreeRow, skill: String?)
        /// The name of a new file being typed among the rows of the skill named.
        case newName(skill: String?)
    }

    /// The automation's folder.
    package var slug: String
    package var item: Item
    /// How many rows it lies under.
    package var nesting = 0
    /// Whether it shows the rows under it; a file has none to show.
    package var isExpanded = false

    package var id: String {
        switch item {
        case .automation: "automation/\(slug)"
        case .skill(let name): "skill/\(slug)/\(name)"
        case .file(let row, let skill): Self.fileID(slug, AutomationsPage.pathInFolder(row.node.path, skill: skill))
        case .newName(let skill): "new/\(slug)/\(skill ?? "")"
        }
    }

    /// The ``id`` of a file's or folder's row, by its path in the automation's folder.
    package static func fileID(_ slug: String, _ path: String) -> String {
        "file/\(slug)/\(path)"
    }

    /// True for the field of a new file's name, which is not a row for the keys to stand on.
    package var isNewName: Bool {
        if case .newName = item { return true }
        return false
    }

    /// The row as the keys of the tree see it: all but a file expands and collapses.
    package var keyNode: TreeNode {
        let canExpand: Bool
        if case .file(let row, _) = item { canExpand = row.node.isFolder } else { canExpand = true }
        return TreeNode(depth: nesting, isFolder: canExpand, isExpanded: isExpanded)
    }
}

/// What Settings › Automations keeps while the window lives: the selection, the file open, the sizes, and what it
/// read of the folders.
@Observable
package final class AutomationsPageState {
    package static let defaultTreeWidth: Double = 300

    package var selection: AutomationSelection?
    package var section = AutomationSection.general
    /// The file shown instead of the settings of what is selected, by its path in the skill or the automation.
    package private(set) var openFile: String?
    /// The rows that show what they hold: an automation by its folder, a skill by `folder/skill`.
    package var expanded: Set<String> = []
    /// The folders of files that show what they hold, by ``textKey(_:_:)``; a folder not here doesn't, so a long `data`
    /// stays one row until opened.
    package var expandedFolders: Set<String> = []
    package var treeWidth = AutomationsPageState.defaultTreeWidth
    package var naming: AutomationFileNaming?
    /// The folder's row the arrows stand on, by ``AutomationTreeRow/id``: it is lit and what shows stays, as a folder has
    /// nothing to show.
    ///
    /// Picking any other row ends it.
    package var folderCursor: String?
    /// True once: the shown name takes the focus, as Rename and `+ Add` ask.
    package var focusesName = false
    /// The run open in Runs, `nil` for the list.
    package var openRun: UUID?
    /// Why the last change failed, in the panel's head.
    package var problem: String?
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
    /// The files whose editor found them changed on disk, by ``textKey(_:_:)``: nothing of them is written until the
    /// bar over the editor is answered, also after the page closes.
    package private(set) var conflicts: [String: ExternalChange] = [:]
    /// The files whose editor holds text typed since its last save, by ``textKey(_:_:)``.
    @ObservationIgnored package private(set) var unsaved: Set<String> = []
    /// Saves on their way to disk, by ``textKey(_:_:)``.
    @ObservationIgnored private var saving: [String: Int] = [:]
    /// When a version of a file the editor held text over turned up on disk, by ``textKey(_:_:)``.
    @ObservationIgnored private var changedOnDisk: [String: Date] = [:]

    package var shown: AutomationShown { AutomationShown(selection: selection, openFile: openFile) }

    /// True while a file is shown instead of the settings of what is selected.
    package var isFileRowLit: Bool { openFile != nil }

    package init() {}

    // MARK: - Selecting

    /// Selects an automation: its settings show, from `General`.
    package func select(slug: String) {
        folderCursor = nil
        selection = .automation(slug: slug)
        section = .general
        openFile = nil
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Selects a skill: its settings show.
    package func select(skill name: String, in slug: String) {
        folderCursor = nil
        selection = .skill(slug: slug, name: name)
        openFile = nil
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Opens a file of the automation in place of its settings.
    package func open(file path: String, in slug: String) {
        folderCursor = nil
        selection = .automation(slug: slug)
        openFile = path
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Opens a file of a skill by its path in the skill.
    package func open(file path: String, ofSkill name: String, in slug: String) {
        folderCursor = nil
        selection = .skill(slug: slug, name: name)
        openFile = path
        naming = nil
        openRun = nil
        problem = nil
    }

    /// A row's menu opens: what shows stays, a section, a run or a file of any automation.
    ///
    /// Only a click moves it, and the items that show their row do so themselves.
    package func menuOpens() {
        folderCursor = nil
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
    package func openLinkedFile(_ path: String, fromSkill skill: String?, in slug: String) -> Bool {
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

    /// Selects a row when nothing is, and leaves a row that is gone; the row stays collapsed, as every automation is
    /// until opened.
    package func settle(on entries: [AutomationEntry]) {
        if let selection, entries.contains(where: { $0.slug == selection.slug }) { return }
        selection = entries.first.map { .automation(slug: $0.slug) }
        folderCursor = nil
        openFile = nil
        naming = nil
        openRun = nil
    }

    /// Whether a row shows what it holds.
    package func toggle(_ key: String) {
        if expanded.remove(key) == nil { expanded.insert(key) }
    }

    /// Whether the folder at `path` in the automation's folder hides what it holds.
    package func isCollapsed(folder path: String, in slug: String) -> Bool {
        !expandedFolders.contains(Self.textKey(slug, path))
    }

    /// Shows or hides what the folder at `path` in the automation's folder holds; what is open and shown stays.
    package func toggle(folder path: String, in slug: String) {
        expandedFolders.formSymmetricDifference([Self.textKey(slug, path)])
    }

    /// Shows the rows down to `folder`: the automation's, the skill's and each folder on the way.
    ///
    /// - Parameters:
    ///   - folder: The folder by its path in the skill or the automation; empty for the root.
    ///   - skill: The skill it lies in, `nil` for the automation's own.
    ///   - slug: The automation's folder.
    package func showRows(downTo folder: String, skill: String?, in slug: String) {
        expanded.insert(slug)
        if let skill { expanded.insert(Self.skillKey(slug, skill)) }
        let way = folder.isEmpty ? [] : [folder] + FolderTreeNode.folders(above: folder)
        for path in way {
            expandedFolders.insert(Self.textKey(slug, AutomationsPage.pathInFolder(path, skill: skill)))
        }
    }

    /// The rows that show of `tree`, a tree of the automation's own files or of the files of `skill`.
    package func shownRows(of tree: [FolderTreeNode], skill: String?, in slug: String) -> [FolderTreeRow] {
        FolderTreeNode.rows(of: tree) { isCollapsed(folder: AutomationsPage.pathInFolder($0, skill: skill), in: slug) }
    }

    // MARK: - The rows

    /// The rows of the automation `slug` that show, top to bottom: the one list the tree draws and its keys walk.
    package func treeRows(of slug: String) -> [AutomationTreeRow] {
        let own = AutomationTreeRow(slug: slug, item: .automation, isExpanded: expanded.contains(slug))
        guard own.isExpanded else { return [own] }
        let all = files[slug] ?? []
        var rows = [own] + fileRows(of: AutomationsPage.ownTree(in: all), skill: nil, under: own)
        for name in AutomationsPage.skills(in: all) {
            let skill = AutomationTreeRow(
                slug: slug,
                item: .skill(name),
                nesting: 1,
                isExpanded: expanded.contains(Self.skillKey(slug, name))
            )
            rows.append(skill)
            if skill.isExpanded {
                rows += fileRows(of: AutomationsPage.skillTree(name, in: all), skill: name, under: skill)
            }
        }
        return rows
    }

    /// The rows that show of a tree of files, with the field of a new file's name in its place.
    private func fileRows(
        of tree: [FolderTreeNode],
        skill: String?,
        under owner: AutomationTreeRow
    ) -> [AutomationTreeRow] {
        let slug = owner.slug
        let shown = shownRows(of: tree, skill: skill, in: slug)
        var rows = shown.map { row in
            let path = AutomationsPage.pathInFolder(row.node.path, skill: skill)
            return AutomationTreeRow(
                slug: slug,
                item: .file(row, skill: skill),
                nesting: owner.nesting + 1 + row.depth,
                isExpanded: row.node.isFolder && !isCollapsed(folder: path, in: slug)
            )
        }
        if let naming, naming.slug == slug, naming.skill == skill, naming.path == nil {
            rows.insert(
                AutomationTreeRow(slug: slug, item: .newName(skill: skill)),
                at: AutomationsPage.placeOfNewName(in: naming.folder, among: shown)
            )
        }
        return rows
    }

    /// Goes to `row` as a click does, except that a folder only takes the light: a click there collapses it.
    package func move(to row: AutomationTreeRow) {
        switch row.item {
        case .automation:
            select(slug: row.slug)
        case .skill(let name):
            select(skill: name, in: row.slug)
        case .file(let file, _) where file.node.isFolder:
            folderCursor = row.id
        case .file(let file, let skill):
            if let skill {
                open(file: file.node.path, ofSkill: skill, in: row.slug)
            } else {
                open(file: file.node.path, in: row.slug)
            }
        case .newName:
            break
        }
    }

    /// Acts on a key of the tree, from the row lit.
    ///
    /// - Parameters:
    ///   - key: The key pressed.
    ///   - rows: The rows the tree draws, top to bottom.
    package func press(_ key: TreeKey, among rows: [AutomationTreeRow]) {
        let current = currentRow(among: rows)
        let shown = rows.filter { !$0.isNewName }
        let index = shown.firstIndex { $0.id == current }
        switch TreeNavigation.step(key, from: index, in: shown.map(\.keyNode)) {
        case .move(let target):
            move(to: shown[target])
        case .expand(let row), .collapse(let row):
            toggle(shown[row])
        case nil:
            break
        }
    }

    /// Expands or collapses `row`.
    package func toggle(_ row: AutomationTreeRow) {
        switch row.item {
        case .automation:
            toggle(row.slug)
        case .skill(let name):
            toggle(Self.skillKey(row.slug, name))
        case .file(let file, let skill):
            toggle(folder: AutomationsPage.pathInFolder(file.node.path, skill: skill), in: row.slug)
        case .newName:
            break
        }
    }

    // MARK: - What is lit

    /// Whether `row` is lit.
    package func isLit(_ row: AutomationTreeRow) -> Bool {
        switch row.item {
        case .automation:
            return isAutomationLit(row.slug)
        case .skill(let name):
            return isSkillLit(name, in: row.slug)
        case .file(let file, let skill):
            let path = AutomationsPage.pathInFolder(file.node.path, skill: skill)
            let lit = litFile(in: row.slug)
            return file.node.isFolder ? isFolderLit(path, in: row.slug, lit: lit) : folderCursor == nil && lit == path
        case .newName:
            return false
        }
    }

    /// The row the keys of the tree act from: the one lit; none is while a skill's settings show under its collapsed
    /// automation, whose row stands in.
    ///
    /// - Parameter rows: The rows shown.
    /// - Returns: Its ``AutomationTreeRow/id``, `nil` with no row selected.
    package func currentRow(among rows: [AutomationTreeRow]) -> String? {
        if let lit = rows.first(where: isLit) { return lit.id }
        guard let slug = selection?.slug else { return nil }
        return rows.first { $0.slug == slug && $0.item == .automation }?.id
    }

    /// The file the tree lights, by its path in the automation's folder; `nil` while no file of `slug` is open.
    package func litFile(in slug: String) -> String? {
        guard let openFile, let selection, selection.slug == slug else { return nil }
        return AutomationsPage.pathInFolder(openFile, skill: selection.skill)
    }

    /// Whether the folder at `path` stands in for the file `lit`: collapsed, with that file in it.
    package func isFolderLit(_ path: String, in slug: String, lit: String?) -> Bool {
        if let folderCursor { return folderCursor == AutomationTreeRow.fileID(slug, path) }
        guard let lit, PathKey.isStrictlyInside(lit, path) else { return false }
        return isCollapsed(folder: path, in: slug)
    }

    /// Whether an automation's row is lit: its settings show, or a file of it is open while it is collapsed.
    package func isAutomationLit(_ slug: String) -> Bool {
        guard folderCursor == nil else { return false }
        guard isFileRowLit else { return selection == .automation(slug: slug) }
        return selection?.slug == slug && !expanded.contains(slug)
    }

    /// Whether a skill's row is lit: its settings show, or a file of it is open while it is collapsed.
    package func isSkillLit(_ name: String, in slug: String) -> Bool {
        guard folderCursor == nil, selection == .skill(slug: slug, name: name) else { return false }
        return !isFileRowLit || !expanded.contains(Self.skillKey(slug, name))
    }

    /// The row ⌫ deletes: the skill whose settings show while its row is in the tree, or the open file while its own
    /// row holds the light.
    ///
    /// A collapsed row lit in the file's place deletes nothing: a folder has no Delete, an automation none under ⌫, and
    /// a skill would take all its files for the one shown; `Delete` in its menu does it. So does a folder the arrows
    /// stand on.
    package var rowToDelete: AutomationRowTarget? {
        guard let selection, folderCursor == nil else { return nil }
        guard let openFile else {
            // Under a collapsed automation the skill's row is out of sight: ⌫ would take what no row shows.
            return expanded.contains(selection.slug) ? selection.skill.map { .skill($0) } : nil
        }
        let path = AutomationsPage.pathInFolder(openFile, skill: selection.skill)
        return isOpenFileRowShown && !AutomationsPage.isFixedFile(path) ? .file(path) : nil
    }

    /// Returns the row ⌫ deletes while the menu at the pointer is open over `target`: an open menu is about its own
    /// row, which a right click on the selected row may leave unlit.
    package func rowToDelete(underMenuOf target: AutomationRowTarget?) -> AutomationRowTarget? {
        target == rowToDelete ? rowToDelete : nil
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
    package func resizeTree(to width: Double) {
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
    /// The rule stands here and not in Delete, as a file may go from outside the page too. An open file gone while
    /// its editor holds text of its own stays open, its bar saying the file went.
    ///
    /// - Parameters:
    ///   - rows: The files in the folder now.
    ///   - slug: The automation's folder.
    ///   - agent: The agent whose save made the folder wait for Allow, which the bar names.
    package func keep(files rows: [AutomationFileRow], of slug: String, changedBy agent: AgentKind? = nil) {
        if files[slug] != rows { files[slug] = rows }
        guard let selection, selection.slug == slug else { return }
        if let skill = selection.skill, !AutomationsPage.skills(in: rows).contains(skill) {
            select(slug: slug)
            return
        }
        guard let openFile else { return }
        let path = AutomationsPage.pathInFolder(openFile, skill: selection.skill)
        guard !rows.contains(where: { $0.path == path }) else { return }
        let key = Self.textKey(slug, path)
        if holdsText(at: key) {
            if conflicts[key] == nil {
                conflicts[key] = ExternalChange(kind: .deleted, snapshot: .missing, date: .now, agent: agent)
            }
            return
        }
        self.openFile = nil
        section = .general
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

    /// Keeps what a file holds as read for its editor; while the editor holds text of its own, that text stays and the
    /// version read waits for its save.
    package func keep(read text: Data, at key: String) {
        guard !holdsText(at: key) else {
            if texts[key] != text, changedOnDisk[key] == nil { changedOnDisk[key] = .now }
            return
        }
        changedOnDisk[key] = nil
        keep(text: text, at: key)
    }

    /// Keeps why a file could not be read for its editor, unless the editor holds text of its own.
    package func keep(unreadableRead reason: String, at key: String) {
        guard !holdsText(at: key) else { return }
        keep(unreadable: reason, at: key)
    }

    /// True while the editor of the file `key` holds text the disk may not have: typed, on its way, or waiting for the
    /// bar's answer.
    package func holdsText(at key: String) -> Bool {
        unsaved.contains(key) || saving[key] != nil || conflicts[key] != nil
    }

    /// Notes whether the editor of the file `key` holds text typed since its last save.
    package func note(edited: Bool, at key: String) {
        if edited { unsaved.insert(key) } else { unsaved.remove(key) }
    }

    /// Notes a save of the file `key` on its way: the text the editor shows stands for the file meanwhile.
    package func startSaving(_ text: Data, at key: String) {
        saving[key, default: 0] += 1
        keep(text: text, at: key)
    }

    /// Notes the end of a save of the file `key`.
    package func endSaving(at key: String) {
        guard let count = saving[key] else { return }
        saving[key] = count > 1 ? count - 1 : nil
    }

    /// Notes what a save of the file `key` found on disk instead of the version its editor grew from.
    ///
    /// - Parameters:
    ///   - kind: What is on disk now.
    ///   - snapshot: The bytes on disk.
    ///   - key: The file.
    ///   - agent: The agent whose save made the folder wait for Allow, `nil` when none did.
    package func found(_ kind: ExternalChange.Kind, snapshot: DiskSnapshot, at key: String, agent: AgentKind?) {
        let date = changedOnDisk[key] ?? .now
        conflicts[key] = ExternalChange(kind: kind, snapshot: snapshot, date: date, agent: agent)
    }

    /// Ends the bar over the editor of the file `key`: its text and the disk agree again, or the editor let go of it.
    package func resolve(_ key: String) {
        conflicts[key] = nil
        changedOnDisk[key] = nil
        unsaved.remove(key)
    }

    /// Closes the file `key` shown without writing it, as the bar's Close does for a file gone from disk.
    package func closeConflicted(_ key: String, of slug: String) {
        resolve(key)
        guard let selection, selection.slug == slug, let openFile,
            Self.textKey(slug, AutomationsPage.pathInFolder(openFile, skill: selection.skill)) == key,
            files[slug]?.contains(where: { Self.textKey(slug, $0.path) == key }) != true
        else { return }
        self.openFile = nil
        section = .general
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
        AutomationEditedFile(slug: slug, path: path).key
    }
}
