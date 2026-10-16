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

/// What Settings › Flows shows besides the flows: the flow picked, the open line, a new line, the
/// dialogs, the last failed change.
///
/// Fields save on their own, also as they close (Done, another line, another flow), so a save can
/// arrive after its line closed; ``lineToSave(_:in:)`` still names a new line then, and drops a save
/// for a line just deleted.
@Observable
package final class FlowsPageState {
    /// A line + Add opened; it is written once one of its fields is saved.
    package struct Draft: Sendable, Equatable {
        package var flow: String
        package var addition: FlowAddition
        /// The line as filled in; its id becomes a file name on the first save.
        package var line: FlowLine
    }

    /// The flow shown, by slug; `nil` or a gone flow shows the default one.
    package var flow: String?
    /// The open line by id; ``FlowsPage/draftID`` for a new line not saved yet.
    package private(set) var openLine: String?
    /// The new line while it is open.
    package private(set) var draft: Draft?
    /// Earlier versions of the open line, for History.
    package var history: [FlowHistoryEntry] = []
    package var isRenaming = false
    package var newName = ""
    package var isDeleting = false
    /// The last change that failed.
    package var problem: FlowProblem?
    /// The tab Edit with the agent opened, for the line under the flow's head.
    package var agentOpened: AgentTab?
    /// A plugin that runs something, shown with what it runs until the user allows it or not.
    package var pluginQuestion: FlowPluginQuestion?
    /// Import › Claude plugin from git… asks for the repository.
    package var isAskingGit = false
    package var gitSource = ""
    /// The agents and skills of `~/.claude` to pick from while that sheet is open.
    package var homeItems: [ClaudeHomeItem]?
    /// The paths of the picked ones.
    package var homePicked: Set<String> = []
    /// What an import, update or export is doing or why it failed, under the flow's head.
    package var importNote: ImportNote?

    /// A line under the flow's head about an import, an update or an export.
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

    package init() {}

    /// Opens line `id`, or closes the open one for `nil`.
    package func open(_ id: String?) {
        if let draft, id != draft.line.id {
            closedDraft = draft
            self.draft = nil
        }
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

    /// Opens an empty line of `addition` in `flow`.
    package func add(_ addition: FlowAddition, to flow: String) {
        open(nil)
        removed = nil
        draft = Draft(flow: flow, addition: addition, line: FlowsPage.blank(addition, id: FlowsPage.draftID))
        openLine = FlowsPage.draftID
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
    /// its fields saved; later saves keep that name.
    package func lineToSave(_ line: FlowLine, in flow: Flow) -> FlowLine? {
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
