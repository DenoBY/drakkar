import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What the page's + Add menu creates, empty and selected: a line of a kind, of one agent or shared by all.
package struct FlowAddition: Sendable, Hashable {
    package var agent: AgentKind?
    package var kind: FlowPlace.Kind

    package init(agent: AgentKind?, kind: FlowPlace.Kind) {
        self.agent = agent
        self.kind = kind
    }

    /// What the section of `agent` can get, `nil` for Shared, in the menu's order.
    package static func all(of agent: AgentKind?) -> [FlowAddition] {
        let kinds: [FlowPlace.Kind] = agent == nil ? [.rule, .skill] : [.hook, .subagent, .skill, .rule]
        return kinds.map { FlowAddition(agent: agent, kind: $0) }
    }

    /// The menu item's words, the kind's own name.
    package var label: String { FlowsPage.kindLabel(of: kind) }
}

/// Why a line waits for the user's Allow, as the page names it.
package enum FlowWaitReason: Sendable, Hashable {
    /// An agent's tool call wrote it.
    case added(AgentKind)
    /// It runs something nobody was asked about, with no change Drakkar saw.
    case runs
    case imported
    /// It was changed outside Drakkar.
    case outside
}

/// An earlier version of a line's own file or of another file of its folder, as the History menu lists it.
package struct FlowHistoryEntry: Sendable, Hashable {
    /// The file's text then.
    package var text: String
    /// When it was replaced.
    package var date: Date?
    /// Who wrote it; `nil` when Drakkar did not note it.
    package var changedBy: FlowVersionAuthor?
}

/// A project in the Projects… list of a flow.
package struct FlowProjectChoice: Sendable, Hashable, Identifiable {
    package var root: URL
    package var name: String
    /// True when the project adds this flow to the default, or runs the default alone in its list.
    package var isTicked: Bool
    /// Empty when ticked; otherwise what the project runs: `Default only` or `Default + Fast`.
    package var note: String
    /// False for a project ticked in the default flow's list: it adds to the default only by
    /// getting a flow of its own.
    package var canToggle: Bool

    package var id: String { PathKey.normalized(root) }
}

/// What Settings › Flows shows of a flow, worked out from the flow alone.
package enum FlowsPage {
    /// The id the page gives a new group, and the name it gives a new line, until it is saved.
    package static let draftID = "+new"

    /// Whether `id` is of a new line not saved yet.
    package static func isDraft(_ id: String) -> Bool {
        FlowPlace.parse(id, agents: AgentKind.agents)?.place.name == draftID
    }

    /// Whether `path` is the file with the text of line `id`, rather than another file of its folder.
    package static func isMainFile(_ path: String, of id: String) -> Bool {
        FlowPlace.parse(id, agents: AgentKind.agents)?.place.mainFileName == path
    }

    /// What group `id` of `flow` holds, in words: `1 skill · 2 hooks`, or `empty`.
    package static func summary(ofGroup id: String, in flow: Flow) -> String {
        let kinds = flow.lines.filter { $0.group == id }.map(\.kind)
        let parts = FlowPlace.Kind.allCases.compactMap { kind -> String? in
            let count = kinds.count { $0 == kind }
            return count == 0 ? nil : plural(count, kindLabel(of: kind).lowercased())
        }
        return parts.isEmpty ? "empty" : parts.joined(separator: " · ")
    }

    /// The one field of the open line that shows all a line runs, its own file; `nil` when part of it is in another file.
    private static func runningField(of line: FlowLine, loading: any FlowLoadCommands) -> String? {
        switch line.kind {
        case .hook: line.files.isEmpty ? line.text : nil
        case .skill, .subagent:
            line.runsByItself(loading: loading) == FlowLine(line.place, text: line.text).runsByItself(loading: loading)
                ? line.text : nil
        case .rule: nil
        }
    }

    // MARK: - New lines

    package static func blank(_ addition: FlowAddition) -> FlowLine {
        let name = draftID
        let place = FlowPlace(agent: addition.agent, kind: addition.kind, name: name)
        let text =
            switch addition.kind {
            case .rule: ""
            case .subagent: addition.agent?.definition?.flowDialect?.blankSubagent(named: name) ?? markdown(named: name)
            case .skill: markdown(named: name)
            case .hook: "{\n  \"hooks\": {}\n}\n"
            }
        return FlowLine(place, title: "", text: text)
    }

    private static func markdown(named name: String) -> String { "---\nname: \(name)\ndescription: \n---\n" }

    /// The new line `draft` with its file name: made from its title, unique in `flow`.
    package static func named(_ draft: FlowLine, in flow: Flow, reserved: [String]) -> FlowLine {
        renamed(draft, to: freeName(draft.title, for: draft.place, in: flow, reserved: reserved))
    }

    private static func freeName(_ title: String, for place: FlowPlace, in flow: Flow, reserved: [String]) -> String {
        let alike = flow.lines.map(\.place).filter { $0.folder == place.folder }.map(\.name)
        return FlowSlug.make(
            from: title,
            taken: Set(alike),
            fallback: kindLabel(of: place.kind).lowercased(),
            reserved: reserved
        )
    }

    /// `line` with the file name `name`, which its own header follows: a skill and a subagent say their name there.
    package static func renamed(_ line: FlowLine, to name: String) -> FlowLine {
        var renamed = line
        renamed.place.name = name
        if line.kind == .subagent, let dialect = line.agent?.definition?.flowDialect {
            renamed.text = dialect.subagent(line.text, renamedFrom: line.place.name, to: name)
            return renamed
        }
        guard line.kind == .skill || line.kind == .subagent else { return renamed }
        renamed.text = Frontmatter.renamed(line.text, from: line.place.name, to: name)
        return renamed
    }

    /// Whether a save from the page allows `line` to run.
    ///
    /// Only when the user made it or changed its file; its name, group and switch leave a line that waits for Allow
    /// waiting. A line waiting for Allow is allowed only by a rewrite of its own file when that is all it runs: with a
    /// script next to it, the script would run unseen.
    ///
    /// - Parameters:
    ///   - line: The line as saved.
    ///   - old: The line it replaces; `nil` for a line the user made.
    ///   - flow: The flow's slug.
    ///   - wasWaiting: Whether `old` waits for Allow.
    ///   - loading: What the agents run by themselves as they load a skill's text.
    /// - Returns: Whether the save approves what `line` runs.
    package static func approves(
        _ line: FlowLine,
        replacing old: FlowLine?,
        inFlow flow: String,
        wasWaiting: Bool,
        loading: any FlowLoadCommands
    ) -> Bool {
        guard let old else { return true }
        guard old.approvalText(inFlow: flow, loading: loading) != line.approvalText(inFlow: flow, loading: loading)
        else { return false }
        guard wasWaiting else { return true }
        guard let field = runningField(of: line, loading: loading) else { return false }
        return field != runningField(of: old, loading: loading)
    }

    /// Whether Revert allows `line`, the line as it was when opened, to run: as a save does, but never
    /// a line that was waiting for Allow then, so undoing an edit cannot approve the agent's command.
    package static func revertApproves(
        _ line: FlowLine,
        replacing old: FlowLine?,
        inFlow flow: String,
        wasWaiting: Bool,
        loading: any FlowLoadCommands
    ) -> Bool {
        !wasWaiting && approves(line, replacing: old, inFlow: flow, wasWaiting: false, loading: loading)
    }

    /// The failed change `action` (`save`, `allow`) of line `id`, in words, with the file to reveal.
    package static func problem(
        _ error: any Error,
        action: String,
        line id: String,
        flowsFolder: URL?
    ) -> FlowProblem {
        let file: URL? =
            switch error as? FlowStoreError {
            case .brokenManifest(let flow): flowsFolder?.appending(path: flow).appending(path: FlowFile.manifestName)
            case .writeFailed(let path, _): URL(filePath: path)
            default: nil
            }
        let reason = (error as? FlowStoreError)?.phrase ?? ErrorText.of(error)
        return FlowProblem(line: id, text: "Couldn’t \(action): \(reason)", file: file)
    }

    /// A failed change of a flow in words.
    package static func failure(_ error: any Error, action: String) -> String {
        problem(error, action: action, line: "", flowsFolder: nil).text
    }

    /// Why a file of a line's folder can't have the name it was given; `nil` for any other failure.
    static func fileNameProblem(_ error: FlowStoreError) -> String? {
        switch error {
        case .invalidFilePath, .fileTaken: error.phrase
        default: nil
        }
    }

    /// The History entry of an earlier text.
    static func entry(_ version: FlowLineVersion) -> FlowHistoryEntry {
        FlowHistoryEntry(
            text: version.text,
            date: stampFormat.date(from: version.stamp),
            changedBy: version.changedBy
        )
    }

    private static let stampFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return format
    }()

    // MARK: - Flows

    /// The flows in list order: the default first, then the rest by name.
    package static func ordered(_ flows: [Flow], default slug: String?) -> [Flow] {
        flows.filter { $0.slug == slug } + flows.filter { $0.slug != slug }
    }

    /// `name`, or `name 2`, `name 3`… when a flow already has it.
    package static func unusedName(_ name: String, among flows: [Flow]) -> String {
        let taken = Set(flows.map { $0.name.lowercased() })
        return NumberedName.free(name, separator: " ") { taken.contains($0.lowercased()) }
    }

    /// The note under a flow's name in the list.
    ///
    /// The default flow reaches every project, a flow of its own adding to it; the ★ already marks
    /// it, so the note says who it reaches. Other flows: the projects that add them, `not used`, or
    /// `empty` when no line does anything.
    package static func listNote(of flow: Flow, isDefault: Bool, projects: [String]) -> String {
        if isDefault { return "all projects" }
        if !projects.isEmpty { return projects.joined(separator: ", ") }
        return flow.lines.contains(where: flow.isActive) ? "not used" : "empty"
    }

    /// What the search of Settings finds the lines by besides their kinds.
    package static func lineSearchWords(agents: [AgentKind]) -> [String] {
        agents.map { "ask \($0.displayName)" } + ["check", "command"]
    }

    /// The tooltip of a waiting line's switch: `Allow it first` for one an agent added, who added it not
    /// being shown, or `Allow it first: it runs something`.
    package static func waitingSwitchHelp(_ reason: FlowWaitReason) -> String {
        switch reason {
        case .added: "Allow it first"
        case .runs, .imported: "Allow it first: it runs something"
        case .outside: "Allow it first: it was changed outside Drakkar"
        }
    }

    /// The footnote under the Projects… list of the default flow or of another one.
    package static func projectsFootnote(isDefault: Bool) -> String {
        isDefault
            ? "Default reaches every project. A tick here takes a project's own flow away from it."
            : "A project adds one flow to Default. Ticked — it adds this one; unticked — Default only."
    }

    /// The broken files shown under the head of `flow`: its own and those of no flow at all.
    package static func issues(_ issues: [FlowIssue], of flow: String, flows: [Flow]) -> [FlowIssue] {
        let slugs = Set(flows.map(\.slug))
        return issues.filter { issue in
            let folder = issue.file.split(separator: "/").first.map(String.init) ?? issue.file
            return folder == flow || !slugs.contains(folder)
        }
    }
}
