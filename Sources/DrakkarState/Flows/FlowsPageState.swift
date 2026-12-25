import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// A change on Settings › Flows that failed, shown inside the line it was for.
package struct FlowProblem: Sendable, Hashable {
    /// The line it was for.
    package var line: String
    /// `Couldn't save: …`.
    package var text: String
    /// The file to show in Finder, when the problem is a file.
    package var file: URL?

    package init(line: String, text: String, file: URL? = nil) {
        self.line = line
        self.text = text
        self.file = file
    }
}

/// A group of a flow, as a dialog asks about it while the page may show another flow.
package struct FlowGroupRef: Sendable, Hashable {
    /// The flow, by slug.
    package var flow: String
    /// The group, by id.
    package var group: String

    package init(flow: String, group: String) {
        self.flow = flow
        self.group = group
    }
}

/// A dialog of Settings › Flows, with the flow (and group) it was opened for.
package enum FlowsDialog: Sendable, Hashable {
    /// Delete a flow, by slug.
    case deleteFlow(String)
    /// Delete a group and its lines.
    case deleteGroup(FlowGroupRef)
    /// Rename a flow, by slug.
    case rename(String)
}

/// A file of a line's folder being named over its text: a new one, or one renamed.
package struct FlowFileNaming: Sendable, Equatable, Identifiable {
    package let id = UUID()
    /// The flow, by slug.
    package let flow: String
    /// The line, by id.
    package let line: String
    /// The folder of the line the name is typed from; empty for its root.
    package let folder: String
    /// The file renamed, by its path in the line's folder; `nil` for a new one.
    package let path: String?
    /// The file that showed as the name opened: the new file opens only if nothing else was picked since.
    let startedOn: String?
    /// The name as typed; a `/` in it makes folders.
    package var name: String
    /// Why the folder can't take the name given last; it goes as the name changes.
    package var problem: String?

    /// The path it gives in the line's folder.
    var typedPath: String {
        FolderTreeNode.join(folder, name.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// What Settings › Flows shows besides the flows: the flow picked, what is selected in its tree and which file of it
/// is open, a new line or group, the collapsed groups, the agent the tree is filtered by, the dialogs, the last failed
/// change.
///
/// Fields and editors save on their own, also as they close (another selection, the page going), so a save can arrive
/// after its line was deselected; ``lineToSave(_:in:)``, ``groupToSave(_:in:)`` and ``mayWrite(_:)`` still name a new
/// line or group then, and drop a save for one just deleted.
@Observable
package final class FlowsPageState {
    /// A line + Add opened; it is written once one of its fields is saved.
    package struct Draft: Sendable, Equatable {
        package var flow: String
        /// The line as filled in; its id becomes a file name on the first save.
        package var line: FlowLine
    }

    /// A group + Add or New group… opened; it is written once its name is saved.
    package struct GroupDraft: Sendable, Equatable {
        package var flow: String
        /// The group as filled in; its id is made from its name on the first save.
        package var group: FlowGroup
        /// The line New group… was picked in; it moves into the group once the group is written.
        package var moving: String?
    }

    /// A group to write, with the line to move into it once it is written.
    package struct GroupSave: Sendable, Equatable {
        package var group: FlowGroup
        package var moving: String?
    }

    /// The flow shown, by slug; `nil` or a gone flow shows the default one.
    package var flow: String?
    /// What the tree has selected; ``FlowsPage/draftID`` names a new line or group not saved yet.
    package private(set) var selection: FlowSelection?
    /// The file picked in the tabs of the selected line, by its path in the line's folder; `nil` shows its first.
    package private(set) var openFile: String?
    /// The agent whose section the tree shows next to Shared; `nil` for every agent's.
    package private(set) var agentFilter: AgentKind?
    /// The new line while it is selected.
    package private(set) var draft: Draft?
    /// The new group while it is selected.
    package private(set) var groupDraft: GroupDraft?
    /// The group Delete group and its lines… asks about, with its flow.
    package var deletingGroup: FlowGroupRef?
    /// Earlier versions of the open file, for History.
    package internal(set) var history: [FlowHistoryEntry] = []
    /// The flow Rename flow asks a name for, by slug.
    package var renamingFlow: String?
    package var newName = ""
    /// The flow Delete flow asks about, by slug.
    package var deletingFlow: String?
    /// The last change that failed.
    package var problem: FlowProblem?
    /// What a change of the whole flow left to say, under the page's head.
    package var flowNote: FlowNote?
    /// Width of the tree in points, within ``treeWidths``.
    package internal(set) var treeWidth = FlowsPageState.defaultTreeWidth
    /// The name typed for a file of a line, while its row is open.
    package internal(set) var fileNaming: FlowFileNaming?
    /// Height of a line's fields in points as the border above its text was dragged, the same for every
    /// line for as long as the window's page state lives; `nil` for as tall as the fields are.
    package var fieldsHeight: Double?
    /// The modes picked in the file editor, by ``editorModeKey(_:)``.
    package let editorModes = SettingsEditorModes()

    /// A line under the page's head: why a change of the flow failed, or what Export or Import left out.
    package struct FlowNote: Sendable, Hashable {
        /// The flow it is about.
        package var flow: String
        package var text: String
        package var isProblem: Bool

        package init(flow: String, text: String, isProblem: Bool) {
            self.flow = flow
            self.text = text
            self.isProblem = isProblem
        }
    }

    /// A new line that closed; the saves its fields make as they close still belong to it.
    @ObservationIgnored var closedDraft: Draft?
    /// Lines deleted from the page; the saves their fields and editors make as they close are dropped.
    @ObservationIgnored var removed: Set<FlowLineRef> = []
    /// Files of lines deleted or renamed from the page; their editors' saves are dropped.
    @ObservationIgnored var removedFiles: Set<FlowEditorAddress> = []
    /// A new group that closed; the saves its fields make as they close still belong to it.
    @ObservationIgnored private var closedGroupDraft: GroupDraft?
    /// Groups ungrouped or deleted from the page; the saves their fields make as they close are dropped.
    @ObservationIgnored var removedGroups: Set<FlowGroupRef> = []
    var collapsedGroups: Set<String> = []
    /// The row selected without the tree (Show on a notice, an Undo, a move into a group), as `flow/row`: its group
    /// shows it until the user collapses that.
    var revealed: String?

    /// The words no name of a new line or group may start with (``FlowsStore/reservedNames``).
    @ObservationIgnored private let reservedNames: [String]

    package init(reservedNames: [String]) {
        self.reservedNames = reservedNames
    }

    package var openLine: String? { selection?.line }

    package var openGroup: String? { selection?.group }

    /// Selects `selection` in the tree, or nothing for `nil`, on its first file.
    ///
    /// A new line or group not selected any more closes; its late saves still belong to it.
    package func select(_ selection: FlowSelection?) {
        if let draft, selection?.line != draft.line.id {
            closedDraft = draft
            self.draft = nil
        }
        if let groupDraft, selection?.group != groupDraft.group.id {
            closedGroupDraft = groupDraft
            self.groupDraft = nil
        }
        self.selection = selection
        openFile = nil
        history = []
        problem = nil
    }

    package func open(file path: String) {
        openFile = path
        history = []
    }

    package func show(flow: String, line: String?) {
        show(line.map(FlowSelection.line), in: flow)
    }

    /// Shows `flow` with `selection` selected in sight, whatever the tree was filtered by.
    package func show(_ selection: FlowSelection?, in flow: String) {
        self.flow = flow
        select(selection)
        if let agent = selection?.agent, let agentFilter, agent != agentFilter { self.agentFilter = nil }
        keepSelectionInSight(in: flow)
    }

    /// Opens an empty line of `addition` in `flow`, inside group `group` when one is given.
    package func add(_ addition: FlowAddition, to flow: String, group: String? = nil) {
        select(nil)
        var line = FlowsPage.blank(addition)
        line.group = group
        draft = Draft(flow: flow, line: line)
        // A new line deleted before keeps no hold on this one.
        removed.remove(FlowLineRef(flow: flow, line: line.id))
        show(.line(line.id), in: flow)
    }

    /// Shows only what `agent` gets, or every agent's for `nil`; what is selected stays while its row does.
    package func filter(by agent: AgentKind?, in flow: Flow, flows: FlowsStore) {
        agentFilter = agent
        guard let agent, let picked = selection?.agent, picked != agent else { return }
        select(tree(of: flow, flows: flows).lazy.flatMap(\.flattened).first?.selection)
    }

    // MARK: - Dialogs

    /// The dialog to show next, one at a time.
    package var pendingDialog: FlowsDialog? {
        if let deletingFlow { return .deleteFlow(deletingFlow) }
        if let deletingGroup { return .deleteGroup(deletingGroup) }
        if let renamingFlow { return .rename(renamingFlow) }
        return nil
    }

    /// Takes `dialog` down as it is answered; a dialog of the same kind asked since stays.
    package func close(_ dialog: FlowsDialog) {
        switch dialog {
        case .deleteFlow(let flow) where deletingFlow == flow: deletingFlow = nil
        case .deleteGroup(let group) where deletingGroup == group: deletingGroup = nil
        case .rename(let flow) where renamingFlow == flow: renamingFlow = nil
        default: break
        }
    }

    // MARK: - Groups

    /// Opens a new, empty group in `flow`; `moving` is the line New group… was picked in.
    package func addGroup(to flow: String, moving line: String? = nil) {
        select(nil)
        groupDraft = GroupDraft(flow: flow, group: FlowGroup(id: FlowsPage.draftID, name: ""), moving: line)
        removedGroups.remove(FlowGroupRef(flow: flow, group: FlowsPage.draftID))
        show(.group(FlowsPage.draftID, in: nil), in: flow)
    }

    /// Closes group `id` of `flow` as it is ungrouped or deleted; a new group is dropped, never saved.
    package func removeGroup(_ id: String, in flow: String) {
        select(nil)
        groupDraft = nil
        if closedGroupDraft?.group.id == id || id == FlowsPage.draftID { closedGroupDraft = nil }
        removedGroups.insert(FlowGroupRef(flow: flow, group: id))
    }

    /// The group to write for a save made on the page, `nil` when it must not be written.
    ///
    /// A new group is written once it has a name, getting its id from it, also when it closed before
    /// its fields saved; later saves keep that id. The first write carries the line New group… was
    /// picked in, to move into it.
    package func groupToSave(_ group: FlowGroup, in flow: Flow) -> GroupSave? {
        if removedGroups.contains(FlowGroupRef(flow: flow.slug, group: group.id)) { return nil }
        let isNew = group.id == FlowsPage.draftID
        if let draft = groupDraft, draft.flow == flow.slug, draft.group.id == group.id || isNew {
            guard let saved = named(group, as: draft, in: flow) else {
                groupDraft?.group = group
                return nil
            }
            groupDraft?.group = saved
            groupDraft?.moving = nil
            removedGroups.remove(FlowGroupRef(flow: flow.slug, group: saved.id))
            let moving = draft.group.id == FlowsPage.draftID ? draft.moving : nil
            if openGroup == FlowsPage.draftID {
                selection = .group(saved.id, in: moving.flatMap(flow.line)?.agent)
                keepSelectionInSight(in: flow.slug)
            }
            return GroupSave(group: saved, moving: moving)
        }
        if let closed = closedGroupDraft, closed.flow == flow.slug, isNew || closed.group.id == group.id {
            guard let saved = named(group, as: closed, in: flow) else { return nil }
            closedGroupDraft?.group = saved
            closedGroupDraft?.moving = nil
            return GroupSave(group: saved, moving: closed.group.id == FlowsPage.draftID ? closed.moving : nil)
        }
        return isNew ? nil : GroupSave(group: group, moving: nil)
    }

    private func named(_ group: FlowGroup, as draft: GroupDraft, in flow: Flow) -> FlowGroup? {
        var group = group
        guard draft.group.id == FlowsPage.draftID else {
            group.id = draft.group.id
            return group
        }
        guard !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        group.id = FlowSlug.make(
            from: group.name,
            taken: Set(flow.groups.map(\.id)),
            fallback: "group",
            reserved: reservedNames
        )
        return group
    }

    // MARK: - Lines

    /// Lets saves to `flow` through again: a flow imported under the name of a deleted one has the same lines.
    func forgetRemoved(in flow: String) {
        removed = removed.filter { $0.flow != flow }
        removedFiles = removedFiles.filter { $0.flow != flow }
        removedGroups = removedGroups.filter { $0.flow != flow }
    }

    /// Closes line `id` of `flow` as it is deleted; a new line is dropped, never saved.
    package func remove(_ id: String, in flow: String) {
        select(nil)
        if closedDraft?.line.id == id || FlowsPage.isDraft(id) { closedDraft = nil }
        removed.insert(FlowLineRef(flow: flow, line: id))
    }

    /// The line to write for a save made on the page, `nil` when it must not be written.
    ///
    /// A new line gets its file name from its title on its first save, also when it closed before
    /// its fields saved; later saves keep that name.
    package func lineToSave(_ line: FlowLine, in flow: Flow) -> FlowLine? {
        if removed.contains(FlowLineRef(flow: flow.slug, line: line.id)) { return nil }
        if let draft, draft.flow == flow.slug, draft.line.id == line.id || FlowsPage.isDraft(line.id) {
            let saved = named(line, as: draft, in: flow)
            self.draft?.line = saved
            removed.remove(FlowLineRef(flow: flow.slug, line: saved.id))
            if openLine == draft.line.id {
                selection = .line(saved.id)
                keepSelectionInSight(in: flow.slug)
            }
            return saved
        }
        if let closed = closedDraft, closed.flow == flow.slug, FlowsPage.isDraft(line.id) || closed.line.id == line.id {
            let saved = named(line, as: closed, in: flow)
            closedDraft?.line = saved
            return saved
        }
        return FlowsPage.isDraft(line.id) ? nil : line
    }

    private func named(_ line: FlowLine, as draft: Draft, in flow: Flow) -> FlowLine {
        guard FlowsPage.isDraft(draft.line.id) else { return FlowsPage.renamed(line, to: draft.line.place.name) }
        return FlowsPage.named(line, in: flow, reserved: reservedNames)
    }
}
