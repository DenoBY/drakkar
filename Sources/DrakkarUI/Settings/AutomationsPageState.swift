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

/// A file being named in its tab: a new one, or one renamed.
package struct AutomationFileNaming: Equatable, Identifiable {
    package let id = UUID()
    /// The skill it goes in, `nil` for the automation itself.
    package var skill: String?
    /// The file renamed, by its path in the skill or folder; `nil` for a new one.
    package var path: String?
    /// The name as typed.
    package var name: String
    /// Why the place can't take the name given last; it goes as the name changes.
    package var problem: String?

    package init(skill: String?, path: String?, name: String, problem: String? = nil) {
        self.skill = skill
        self.path = path
        self.name = name
        self.problem = problem
    }
}

/// A menu opened at the pointer over a row or a tab.
struct AutomationContextMenu: Equatable {
    enum Target: Equatable {
        case automation
        case skill(String)
        /// A file by its path in the folder.
        case file(String)
    }

    var target: Target
    var point: CGPoint
}

/// What Settings › Automations keeps while the window lives: the selection, the open tabs, the sizes, and what it
/// read of the folders.
@Observable
package final class AutomationsPageState {
    package static let defaultTreeWidth: Double = 300
    /// The menu at the pointer, by ``SettingsModel/openMenu``.
    static let contextMenuID = "automations.ctx"
    static let modeMenuID = "automations.mode"

    package var selection: AutomationSelection?
    package var section = AutomationSection.general
    /// True when a file's row is what is lit in the tree, rather than the automation's or the skill's.
    package var isFileRowLit = false
    /// The rows that show what they hold: an automation by its folder, a skill by `folder/skill`.
    package var expanded: Set<String> = []
    /// The open tab of each automation, by its folder.
    package var ownTabs: [String: String] = [:]
    /// The open tab of each skill, by `folder/skill`.
    package var skillTabs: [String: String] = [:]
    package var treeWidth = AutomationsPageState.defaultTreeWidth
    /// The height of an automation's fields as the border above its tabs was dragged, for the window; `nil` for the
    /// default.
    package var fieldsHeight: Double?
    /// The same of a skill, which has fewer fields.
    package var skillFieldsHeight: Double?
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

    package init() {}

    // MARK: - Selecting

    /// Selects an automation; the section stays as it was.
    package func select(slug: String) {
        selection = .automation(slug: slug)
        isFileRowLit = false
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Selects a skill.
    package func select(skill name: String, in slug: String) {
        selection = .skill(slug: slug, name: name)
        isFileRowLit = false
        naming = nil
        problem = nil
    }

    /// Opens a file of the automation: a row and its tab are one selection.
    package func open(file path: String, in slug: String) {
        selection = .automation(slug: slug)
        section = .general
        ownTabs[slug] = path
        isFileRowLit = true
        naming = nil
        openRun = nil
        problem = nil
    }

    /// Opens a file of a skill by its path in the skill.
    package func open(file path: String, ofSkill name: String, in slug: String) {
        selection = .skill(slug: slug, name: name)
        skillTabs[Self.skillKey(slug, name)] = path
        isFileRowLit = true
        naming = nil
        problem = nil
    }

    /// Opens a tab of what is selected; the row lights while its parent is expanded.
    package func selectTab(_ path: String) {
        guard let selection else { return }
        switch selection {
        case .automation(let slug):
            ownTabs[slug] = path
            isFileRowLit = expanded.contains(slug) && !path.hasPrefix(AutomationsPage.skillsPrefix)
        case .skill(let slug, let name):
            let key = Self.skillKey(slug, name)
            skillTabs[key] = path
            isFileRowLit = expanded.contains(key)
        }
    }

    /// Opens the file a link in a preview names, as a click on its tab or row does.
    ///
    /// A link in an automation's file goes by the file's path in the folder, and to a file of a skill by selecting
    /// the skill; a link in a skill's file goes by the path in the skill and stays in it. While a name is being
    /// typed the tabs wait for it.
    ///
    /// - Parameters:
    ///   - path: The target, from the root of the file the link is in.
    ///   - skill: The skill of that file, `nil` for the automation's.
    ///   - slug: The automation's folder.
    ///   - automation: Its settings, which order its tabs.
    /// - Returns: False when nothing opened: no such file there, or a name being typed.
    @discardableResult
    func openLinkedFile(_ path: String, fromSkill skill: String?, in slug: String, automation: Automation?) -> Bool {
        guard naming == nil, let rows = files[slug] else { return false }
        if let skill {
            guard AutomationsPage.skillFiles(skill, in: rows).contains(where: { $0.path == path }) else { return false }
            selectTab(path)
            return true
        }
        if AutomationsPage.ownTabs(of: automation, in: rows).contains(where: { $0.path == path }) {
            selectTab(path)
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
        isFileRowLit = false
        naming = nil
        openRun = nil
        if let slug = selection?.slug { expanded.insert(slug) }
    }

    /// Whether a row shows what it holds.
    package func toggle(_ key: String) {
        if expanded.remove(key) == nil { expanded.insert(key) }
    }

    /// The key of a skill among ``expanded`` and ``skillTabs``.
    package static func skillKey(_ slug: String, _ name: String) -> String {
        "\(slug)/\(name)"
    }

    /// Sets the tree's width, kept within what Flows allows.
    func resizeTree(to width: Double) {
        treeWidth = min(max(width, FlowsPageState.treeWidths.lowerBound), FlowsPageState.treeWidths.upperBound)
    }

    // MARK: - Tabs

    /// The tab open for the automation, by its path in the folder.
    package func ownTab(in slug: String, among tabs: [AutomationFileRow]) -> String {
        let open = ownTabs[slug]
        return tabs.contains { $0.path == open } ? (open ?? "") : AutomationsPage.promptFile
    }

    /// The tab open for the skill, by its path in the skill.
    package func skillTab(_ name: String, in slug: String, among tabs: [AutomationFileRow]) -> String {
        let open = skillTabs[Self.skillKey(slug, name)]
        return tabs.contains { $0.path == open } ? (open ?? "") : AutomationSkillFile.fileName
    }

    // MARK: - Naming

    /// Starts naming a new file, or a file renamed, in its tab.
    package func startNaming(skill: String?, path: String? = nil) {
        section = .general
        openRun = nil
        naming = AutomationFileNaming(skill: skill, path: path, name: path ?? "")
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

    /// Keeps the files of an automation.
    package func keep(files rows: [AutomationFileRow], of slug: String) {
        if files[slug] != rows { files[slug] = rows }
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
