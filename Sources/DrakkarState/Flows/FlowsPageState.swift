import DrakkarCore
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

/// A set of a flow, as a dialog asks about it while the page may show another flow.
package struct FlowSetRef: Sendable, Hashable {
    /// The flow, by slug.
    package var flow: String
    /// The set, by id.
    package var set: String

    package init(flow: String, set: String) {
        self.flow = flow
        self.set = set
    }
}

/// A dialog of Settings › Flows, with the flow (and set or plugin) it was opened for.
package enum FlowsDialog: Sendable, Hashable {
    /// Allow a plugin that runs something.
    case allow(FlowPluginQuestion)
    /// Delete a flow, by slug.
    case deleteFlow(String)
    /// Delete a set and its lines.
    case deleteSet(FlowSetRef)
    /// Rename a flow, by slug.
    case rename(String)
    /// Import a plugin from git into a flow, by slug.
    case gitImport(String)
}

/// What Settings › Flows shows besides the flows: the flow picked, the open line or set, a new line
/// or set, the expanded sets, the dialogs, the last failed change.
///
/// Fields save on their own, also as they close (Done, another line, another flow), so a save can
/// arrive after its line closed; ``lineToSave(_:in:)`` and ``setToSave(_:in:)`` still name a new
/// line or set then, and drop a save for one just deleted.
@Observable
package final class FlowsPageState {
    /// A line + Add opened; it is written once one of its fields is saved.
    package struct Draft: Sendable, Equatable {
        package var flow: String
        package var addition: FlowAddition
        /// The line as filled in; its id becomes a file name on the first save.
        package var line: FlowLine
    }

    /// A set "A set" in + Add or New set… opened; it is written once its name is saved.
    package struct SetDraft: Sendable, Equatable {
        package var flow: String
        /// The set as filled in; its id is made from its name on the first save.
        package var set: FlowSet
        /// The line New set… was picked in; it moves into the set once the set is written.
        package var moving: String?
    }

    /// A set to write, with the line to move into it once it is written.
    package struct SetSave: Sendable, Equatable {
        package var set: FlowSet
        package var moving: String?
    }

    /// The flow shown, by slug; `nil` or a gone flow shows the default one.
    package var flow: String?
    /// The open line by id; ``FlowsPage/draftID`` for a new line not saved yet.
    package private(set) var openLine: String?
    /// The new line while it is open.
    package private(set) var draft: Draft?
    /// The set whose Name and About are open, by id; ``FlowsPage/draftID`` for a new set not saved yet.
    package private(set) var openSet: String?
    /// The new set while it is open.
    package private(set) var setDraft: SetDraft?
    /// Sets shown with their lines, as `flow/set`.
    package private(set) var expandedSets: Set<String> = []
    /// The set Delete set and its lines… asks about, with its flow.
    package var deletingSet: FlowSetRef?
    /// Earlier versions of the open line, for History.
    package var history: [FlowHistoryEntry] = []
    /// The flow Rename flow asks a name for, by slug.
    package var renamingFlow: String?
    package var newName = ""
    /// The flow Delete flow asks about, by slug.
    package var deletingFlow: String?
    /// The last change that failed.
    package var problem: FlowProblem?
    /// The tab Edit with the agent opened, for the line under the flow's head.
    package var agentOpened: AgentTab?
    /// Plugins that run something, each shown with what it runs until the user allows it or not,
    /// in the order they were asked about.
    package private(set) var pluginQuestions: [FlowPluginQuestion] = []
    /// The flow Import › Claude plugin from git… asks a repository for, by slug.
    package var gitImportFlow: String?
    package var gitSource = ""
    /// The agents and skills of `~/.claude` to pick from while that sheet is open.
    package var homeItems: [ClaudeHomeItem]?
    /// The paths of the picked ones.
    package var homePicked: Set<String> = []
    /// What an import, update or export is doing or why it or a change of the flow failed, under the
    /// flow's head.
    package var importNote: ImportNote?

    /// A line under the flow's head about an import, an update, an export, or why a change of the
    /// flow (create, rename, duplicate, delete) failed.
    package struct ImportNote: Sendable, Hashable {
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

    /// An agent tab opened to change a flow.
    package struct AgentTab: Sendable, Hashable {
        /// The flow it is about, by slug.
        package var flow: String
        /// The agent in the tab; the line names it.
        package var agent: AgentKind
        /// The project whose window got the tab.
        package var project: String
        package var tabID: UUID

        package init(flow: String, agent: AgentKind, project: String, tabID: UUID) {
            self.flow = flow
            self.agent = agent
            self.project = project
            self.tabID = tabID
        }
    }
    /// A new line that closed; the saves its fields make as they close still belong to it.
    @ObservationIgnored private var closedDraft: Draft?
    /// A line deleted from the page; the saves its fields make as they close are dropped.
    @ObservationIgnored private var removed: (flow: String, line: String)?
    /// A new set that closed; the saves its fields make as they close still belong to it.
    @ObservationIgnored private var closedSetDraft: SetDraft?
    /// A set ungrouped or deleted from the page; the saves its fields make as they close are dropped.
    @ObservationIgnored private var removedSet: (flow: String, set: String)?

    package init() {}

    /// Opens line `id`, or closes the open one for `nil`; an open set closes either way.
    package func open(_ id: String?) {
        if let draft, id != draft.line.id {
            closedDraft = draft
            self.draft = nil
        }
        closeSet()
        if id != nil { removed = nil }
        openLine = id
        history = []
        problem = nil
    }

    /// Shows `flow` with line `line` open, as Show on a flow notice does.
    package func show(flow: String, line: String?) {
        if self.flow != flow { agentOpened = nil }
        self.flow = flow
        open(line)
    }

    /// Opens an empty line of `addition` in `flow`, inside set `set` when one is given.
    package func add(_ addition: FlowAddition, to flow: String, set: String? = nil) {
        open(nil)
        removed = nil
        var line = FlowsPage.blank(addition, id: FlowsPage.draftID)
        line.set = set
        draft = Draft(flow: flow, addition: addition, line: line)
        openLine = FlowsPage.draftID
        if let set { expandedSets.insert(Self.key(set, in: flow)) }
    }

    // MARK: - Dialogs

    /// The dialog to show next, one at a time: the Allow questions first, as they arrive on their own
    /// after a clone; then Delete flow, Delete set, Rename, Import from git.
    package var pendingDialog: FlowsDialog? {
        if let question = pluginQuestions.first { return .allow(question) }
        if let deletingFlow { return .deleteFlow(deletingFlow) }
        if let deletingSet { return .deleteSet(deletingSet) }
        if let renamingFlow { return .rename(renamingFlow) }
        if let gitImportFlow { return .gitImport(gitImportFlow) }
        return nil
    }

    /// Asks `question` after the questions asked before it, so none of them is lost; a question about
    /// the same plugin or copy takes the place of the one not answered yet.
    package func ask(_ question: FlowPluginQuestion) {
        if let index = pluginQuestions.firstIndex(where: { $0.id == question.id }) {
            pluginQuestions[index] = question
        } else {
            pluginQuestions.append(question)
        }
    }

    /// Takes `dialog` down as it is answered; a dialog of the same kind asked since stays.
    package func close(_ dialog: FlowsDialog) {
        switch dialog {
        case .allow(let question): pluginQuestions.removeAll { $0 == question }
        case .deleteFlow(let flow) where deletingFlow == flow: deletingFlow = nil
        case .deleteSet(let set) where deletingSet == set: deletingSet = nil
        case .rename(let flow) where renamingFlow == flow: renamingFlow = nil
        case .gitImport(let flow) where gitImportFlow == flow: gitImportFlow = nil
        default: break
        }
    }

    // MARK: - Sets

    /// Whether set `id` of `flow` shows its lines.
    package func isExpanded(_ id: String, in flow: String) -> Bool {
        expandedSets.contains(Self.key(id, in: flow))
    }

    /// Whether set `id` of the shown `flow` shows its lines: the user expanded it, or the open line is
    /// one of them.
    ///
    /// The open line always stays in sight, however it got into the set: Show on a notice, its Set field,
    /// an agent moving it.
    package func isExpanded(_ id: String, in flow: Flow) -> Bool {
        isExpanded(id, in: flow.slug) || setOfOpenLine(in: flow) == id
    }

    /// Shows or hides the lines of set `id` of the shown `flow`; hiding them closes its Name and About,
    /// and the open line when it is one of them.
    package func toggleExpanded(_ id: String, in flow: Flow) {
        guard isExpanded(id, in: flow) else {
            expandedSets.insert(Self.key(id, in: flow.slug))
            return
        }
        if setOfOpenLine(in: flow) == id { open(nil) }
        expandedSets.remove(Self.key(id, in: flow.slug))
        if openSet == id { openSet(nil, in: flow.slug) }
    }

    /// The set of the open line of `flow`, a new one included.
    private func setOfOpenLine(in flow: Flow) -> String? {
        guard let openLine else { return nil }
        let line = openLine == FlowsPage.draftID ? draft.map(\.line) : flow.line(openLine)
        return line.flatMap(flow.setOf)
    }

    /// Shows the lines of set `id` of `flow`; it never hides them, so it never hides the open line.
    package func expand(_ id: String, in flow: String) {
        expandedSets.insert(Self.key(id, in: flow))
    }

    /// Whether the imported plugin of line `id` of `flow` shows what it holds.
    package func isPluginExpanded(_ id: String, in flow: String) -> Bool {
        isExpanded(Self.pluginKey(id), in: flow)
    }

    /// Shows or hides what the imported plugin of line `id` holds.
    ///
    /// Its rows never open, so nothing open goes out of sight. Sets go through
    /// ``toggleExpanded(_:in:)``, which knows the open line.
    package func togglePlugin(_ id: String, in flow: String) {
        let key = Self.key(Self.pluginKey(id), in: flow)
        if expandedSets.remove(key) == nil { expandedSets.insert(key) }
    }

    /// The plugin's key among the expanded blocks; a set id never starts with `plugin:`, which is
    /// not kebab-case.
    private static func pluginKey(_ id: String) -> String {
        "plugin:" + id
    }

    /// Rename… of set `id`: its lines show and its Name and About open.
    package func rename(_ id: String, in flow: String) {
        expandedSets.insert(Self.key(id, in: flow))
        openSet(id, in: flow)
    }

    /// Opens the Name and About of set `id` of `flow`, or closes the open set for `nil`; an open line
    /// closes.
    package func openSet(_ id: String?, in flow: String) {
        let keep = setDraft.map { $0.flow == flow && $0.set.id == id } ?? false
        let draft = keep ? setDraft : nil
        open(nil)
        if keep {
            setDraft = draft
            closedSetDraft = nil
        }
        guard let id else { return }
        removedSet = nil
        openSet = id
        expandedSets.insert(Self.key(id, in: flow))
    }

    /// Opens a new, empty set in `flow`; `moving` is the line New set… was picked in.
    package func addSet(to flow: String, moving line: String? = nil) {
        open(nil)
        removedSet = nil
        setDraft = SetDraft(flow: flow, set: FlowSet(id: FlowsPage.draftID, name: ""), moving: line)
        openSet = FlowsPage.draftID
    }

    /// Closes set `id` of `flow` as it is ungrouped or deleted; a new set is dropped, never saved.
    package func removeSet(_ id: String, in flow: String) {
        openSet(nil, in: flow)
        setDraft = nil
        if closedSetDraft?.set.id == id || id == FlowsPage.draftID { closedSetDraft = nil }
        expandedSets.remove(Self.key(id, in: flow))
        removedSet = (flow, id)
    }

    /// The set to write for a save made on the page, `nil` when it must not be written.
    ///
    /// A new set is written once it has a name, getting its id from it, also when it closed before
    /// its fields saved; later saves keep that id. The first write carries the line New set… was
    /// picked in, to move into it.
    package func setToSave(_ set: FlowSet, in flow: Flow) -> SetSave? {
        if let removedSet, removedSet.flow == flow.slug, removedSet.set == set.id { return nil }
        if let draft = setDraft, draft.flow == flow.slug, draft.set.id == set.id || set.id == FlowsPage.draftID {
            guard let saved = named(set, as: draft, in: flow) else {
                setDraft?.set = set
                return nil
            }
            setDraft?.set = saved
            setDraft?.moving = nil
            if openSet == FlowsPage.draftID { openSet = saved.id }
            expandedSets.insert(Self.key(saved.id, in: flow.slug))
            return SetSave(set: saved, moving: draft.set.id == FlowsPage.draftID ? draft.moving : nil)
        }
        if let closed = closedSetDraft, closed.flow == flow.slug,
            set.id == FlowsPage.draftID || closed.set.id == set.id
        {
            guard let saved = named(set, as: closed, in: flow) else { return nil }
            closedSetDraft?.set = saved
            closedSetDraft?.moving = nil
            return SetSave(set: saved, moving: closed.set.id == FlowsPage.draftID ? closed.moving : nil)
        }
        return set.id == FlowsPage.draftID ? nil : SetSave(set: set, moving: nil)
    }

    private func named(_ set: FlowSet, as draft: SetDraft, in flow: Flow) -> FlowSet? {
        var set = set
        guard draft.set.id == FlowsPage.draftID else {
            set.id = draft.set.id
            return set
        }
        guard !set.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        set.id = FlowSlug.make(from: set.name, taken: Set(flow.sets.map(\.id)), fallback: "set")
        return set
    }

    private func closeSet() {
        if let setDraft {
            closedSetDraft = setDraft
            self.setDraft = nil
        }
        openSet = nil
    }

    private static func key(_ set: String, in flow: String) -> String {
        "\(flow)/\(set)"
    }

    /// Closes line `id` of `flow` as it is deleted; a new line is dropped, never saved.
    package func remove(_ id: String, in flow: String) {
        open(nil)
        if closedDraft?.line.id == id || id == FlowsPage.draftID { closedDraft = nil }
        removed = (flow, id)
    }

    /// The line to write for a save made on the page, `nil` when it must not be written.
    ///
    /// A new line gets its file name from its title on its first save, also when it closed before
    /// its fields saved; later saves keep that name. A set the user moves the open line into with its
    /// Set field stays expanded after the line closes, as one made with New set… does.
    package func lineToSave(_ line: FlowLine, in flow: Flow) -> FlowLine? {
        let saved = resolved(line, in: flow)
        if let saved, saved.id == openLine, let set = saved.set, flow.line(saved.id)?.set != set {
            expandedSets.insert(Self.key(set, in: flow.slug))
        }
        return saved
    }

    private func resolved(_ line: FlowLine, in flow: Flow) -> FlowLine? {
        if let removed, removed.flow == flow.slug, removed.line == line.id { return nil }
        if let draft, draft.flow == flow.slug, draft.line.id == line.id || line.id == FlowsPage.draftID {
            let saved = named(line, as: draft, in: flow)
            self.draft?.line = saved
            if openLine == FlowsPage.draftID { openLine = saved.id }
            return saved
        }
        if let closed = closedDraft, closed.flow == flow.slug, line.id == FlowsPage.draftID || closed.line.id == line.id
        {
            let saved = named(line, as: closed, in: flow)
            closedDraft?.line = saved
            return saved
        }
        return line.id == FlowsPage.draftID ? nil : line
    }

    private func named(_ line: FlowLine, as draft: Draft, in flow: Flow) -> FlowLine {
        guard draft.line.id == FlowsPage.draftID else { return FlowsPage.renamed(line, to: draft.line.id) }
        return FlowsPage.named(line, addition: draft.addition, in: flow)
    }
}
