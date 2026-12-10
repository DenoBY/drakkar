import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// Answers the flow tools of Drakkar's MCP server (`FlowMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (``AppStore/toolCaller(ofAgent:)``); an unknown or retired
/// pane gets an error result. "This project" is that pane's project, whose agent reaches only the project's own flow
/// (``FlowToolAnswers``); the agent of Scratch has none, reaches every flow and names the one it means. Every save goes
/// through
/// ``FlowsStore`` with `approvedByUser: false`, so a line that runs something waits for the user's
/// Allow; each change is remembered for Undo and shown as a notice in the window of the caller's tab.
/// Nothing here runs git or touches files outside the flows (SEC-5).
@MainActor
final class FlowToolBroker {
    weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    /// Where the calling agent runs, and which agent it is.
    private struct Caller {
        /// The pane's project and tab; `nil` in Scratch.
        let place: (project: ProjectStore, tab: TabModel)?
        /// The pane's agent, as its tab shows it; changes and notices name it.
        let agent: AgentKind
        var root: URL? { place?.project.project.root }
    }

    /// Runs flow tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, let found = app.toolCaller(ofAgent: agentID), !found.isRetired else {
            return .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        }
        guard app.flows.isLoaded else { return .error("Drakkar is still reading the flows. Try again in a moment.") }
        var place: (project: ProjectStore, tab: TabModel)?
        if case .project(let inProject) = found { place = (inProject.project, inProject.tab) }
        let caller = Caller(place: place, agent: found.agent)
        do {
            return try await run(tool, arguments, for: caller)
        } catch {
            return .error(error.message)
        }
    }

    private func run(_ tool: String, _ arguments: [String: JSONValue], for caller: Caller)
        async
        throws(FlowToolArgumentError) -> MCPToolResult
    {
        switch tool {
        case FlowMCPTools.flowsList: return MCPToolResult(text: AgentWorkspaceBroker.text(of: list(for: caller)))
        case FlowMCPTools.flowGet: return try get(arguments, for: caller)
        case FlowMCPTools.flowLineSave: return try await saveLine(arguments, for: caller)
        case FlowMCPTools.flowLineDelete: return try await deleteLine(arguments, for: caller)
        case FlowMCPTools.flowSave: return try await saveFlow(arguments, for: caller)
        case FlowMCPTools.flowSetSave: return try await saveSet(arguments, for: caller)
        default: throw FlowToolArgumentError("Drakkar has no tool \(tool).")
        }
    }

    private var flows: FlowsStore? { app?.flows }

    // MARK: - Reading

    private func list(for caller: Caller) -> JSONValue {
        answers(for: caller)?.list(project: caller.place?.project.project.name) ?? [:]
    }

    private func get(_ arguments: [String: JSONValue], for caller: Caller) throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let flow = try resolve(try FlowToolArguments.flow(arguments), for: caller)
        guard let answers = answers(for: caller) else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: answers.get(flow)))
    }

    /// What the flow tools answer and check by, over the flows as they are now; `nil` once the app is gone.
    private func answers(for caller: Caller) -> FlowToolAnswers? {
        guard let flows else { return nil }
        let chosen = flows.flows.map { ($0.slug, flows.projectNames(following: $0.slug)) }
        return FlowToolAnswers(
            flows: flows.flows,
            defaultFlow: flows.defaultFlow,
            projectFlow: caller.root.flatMap(flows.ownFlow(forProject:)),
            inScratch: caller.root == nil,
            awaiting: flows.awaitingApproval,
            reserved: flows.reservedNames,
            chosenBy: Dictionary(chosen, uniquingKeysWith: { first, _ in first }),
            shared: flows.sharedFlows,
            fold: FlowSlug.folded
        )
    }

    // MARK: - Lines

    private func saveLine(_ arguments: [String: JSONValue], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let parsed: FlowLineArguments
        switch FlowLineArguments.parse(arguments) {
        case .success(let value): parsed = value
        case .failure(let error): throw error
        }
        let flow = try changeable(parsed.flow, for: caller)
        guard let answers = answers(for: caller) else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        let (line, existing) = try answers.line(parsed, in: flow)
        let id = line.id
        guard line != existing else {
            let unchanged = FlowToolAnswers.unchanged(flow: flow.slug, "line", id)
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: unchanged))
        }
        guard let flows else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        do {
            try await flows.saveLine(line, in: flow.slug, approvedByUser: false, changedBy: .agent(caller.agent))
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
        let waiting = flows.isAwaitingApproval(id, in: flow.slug)
        let undo = flows.remember(.line(flow: flow.slug, id: id, previous: existing, written: line), by: caller.agent)
        let title = FlowChangeText.lineTitle(line, previous: existing, agent: caller.agent, loading: flows.loading)
        let allowing = waiting && FlowChangeText.showsAllItRuns(line, title: title) ? line : nil
        notify(title, flow: flow, line: id, allowing: allowing, undo: undo, for: caller)
        let note =
            waiting
            ? "Saved, but it runs a command, so it waits for the user's Allow in Drakkar and does not run until then. "
                + "Tell the user to click Allow \(allowing == nil ? "" : "on the notice or ")in Settings › Flows."
            : "Saved. Sessions in projects on this flow follow it; Always rules from their next start."
        let json: JSONValue = [
            "flow": .string(flow.slug),
            "line": .string(id),
            "created": .bool(existing == nil),
            "waiting_for_allow": .bool(waiting),
            "note": .string(note),
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    private func deleteLine(_ arguments: [String: JSONValue], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let flow = try changeable(try FlowToolArguments.flow(arguments), for: caller)
        let id = try FlowToolArguments.required("id", in: arguments)
        let line = try FlowToolAnswers.lineToDelete(id, in: flow)
        guard let flows else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        do {
            try await flows.deleteLine(id, in: flow.slug)
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
        let undo = flows.remember(.line(flow: flow.slug, id: id, previous: line, written: nil), by: caller.agent)
        notify(
            FlowChangeText.title(caller.agent, "removed", line: line, loading: flows.loading),
            flow: flow,
            line: id,
            undo: undo,
            for: caller
        )
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: ["flow": .string(flow.slug), "deleted": .string(id)]))
    }

    // MARK: - Flows

    private func saveFlow(_ arguments: [String: JSONValue], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let parsed: FlowSaveArguments
        switch FlowSaveArguments.parse(arguments) {
        case .success(let value): parsed = value
        case .failure(let error): throw error
        }
        guard let flows else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        // `flow_save` without `flow` creates, so only rename and duplicate name one.
        let source = parsed.action == .create ? nil : try changeable(parsed.flow, for: caller)
        if parsed.action == .create { try answers(for: caller)?.checkCreate() }
        let slug = try await make(parsed, from: source, in: flows, for: caller)
        guard let flow = flows.flow(slug) else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        let undo: UUID
        let title: String
        if let source, parsed.action == .rename {
            undo = flows.remember(.renamedFlow(slug, previous: source.name, written: flow.name), by: caller.agent)
            title = "\(caller.agent.name) renamed a flow · \(flow.name)"
        } else {
            undo = flows.remember(.createdFlow(slug, lines: flow.lines), by: caller.agent)
            let verb = parsed.action == .duplicate ? "duplicated" : "created"
            title = "\(caller.agent.name) \(verb) a flow · \(flow.name)"
        }
        notify(title, flow: flow, undo: undo, for: caller)
        var json: [String: JSONValue] = ["flow": .string(slug), "name": .string(flow.name)]
        if caller.root != nil {
            switch parsed.action {
            case .create: json["this_project"] = true
            case .duplicate: json["note"] = .string(FlowToolAnswers.duplicateNote)
            case .rename: break
            }
        }
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(json)))
    }

    /// Renames `source`, copies it or creates a flow, as `parsed` asks; a flow an agent of a project creates becomes
    /// its project's own, an empty one added to the default.
    ///
    /// - Returns: The flow's slug.
    private func make(
        _ parsed: FlowSaveArguments,
        from source: Flow?,
        in flows: FlowsStore,
        for caller: Caller
    ) async throws(FlowToolArgumentError) -> String {
        do {
            switch (parsed.action, source) {
            case (.rename, let source?):
                try await flows.renameFlow(source.slug, to: parsed.name)
                return source.slug
            case (.duplicate, let source?):
                return try await flows.duplicateFlow(source.slug, named: parsed.name)
            default:
                let slug = try await flows.createFlow(named: parsed.name)
                if let root = caller.root { flows.setFlow(slug, forProject: root) }
                return slug
            }
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
    }

    // MARK: - Sets

    private func saveSet(_ arguments: [String: JSONValue], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let parsed: FlowSetArguments
        switch FlowSetArguments.parse(arguments) {
        case .success(let value): parsed = value
        case .failure(let error): throw error
        }
        let flow = try changeable(parsed.flow, for: caller)
        let existing = parsed.set.flatMap(flow.set(_:))
        guard let answers = answers(for: caller) else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        let set = try answers.set(parsed, existing: existing, in: flow)
        guard set != existing else {
            let unchanged = FlowToolAnswers.unchanged(flow: flow.slug, "set", set.id)
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: unchanged))
        }
        guard let flows else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        do {
            try await flows.saveSet(set, in: flow.slug, changedBy: .agent(caller.agent))
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
        let undo = flows.remember(.set(flow: flow.slug, id: set.id, previous: existing, written: set), by: caller.agent)
        notify(
            FlowChangeText.setTitle(set, previous: existing, agent: caller.agent),
            flow: flow,
            undo: undo,
            for: caller
        )
        let note =
            existing == nil
            ? "Created. Put lines in it with flow_line_save `set`."
            : "Saved."
        let json: JSONValue = [
            "flow": .string(flow.slug),
            "set": .string(set.id),
            "created": .bool(existing == nil),
            "enabled": .bool(set.enabled),
            "note": .string(note),
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    // MARK: - Helpers

    /// The flow named by `reference` (slug, then name in any case), or the caller's project flow for `nil`.
    private func resolve(_ reference: String?, for caller: Caller) throws(FlowToolArgumentError) -> Flow {
        guard let answers = answers(for: caller) else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        return try answers.resolve(reference)
    }

    /// The flow named by `reference` that `caller` may change (``FlowToolAnswers/changeable(_:)``).
    private func changeable(_ reference: String?, for caller: Caller) throws(FlowToolArgumentError) -> Flow {
        guard let answers = answers(for: caller) else { throw FlowToolArgumentError(FlowToolAnswers.noFlows) }
        return try answers.changeable(reference)
    }

    private func notify(
        _ title: String,
        flow: Flow,
        line: String? = nil,
        allowing: FlowLine? = nil,
        undo: UUID,
        for caller: Caller
    ) {
        guard let app, let flows else { return }
        var noticeWindow = app.appNoticeWindow
        var place = "\(caller.agent.name) in \(ScratchStore.name)"
        var source = NoticeSource.scratch(agent: caller.agent)
        if let (project, tab) = caller.place {
            noticeWindow = app.noticeWindow(for: project)
            // The place names the workspace (its branch's name), not the tab: a tab may be titled
            // "flow: Mine".
            let workspace = project.workspace(of: tab)
            let name = workspace.isMain ? project.mainName : workspace.name
            place = "\(caller.agent.name) in \(project.project.name) · \(name)"
            source = project.noticeSource(of: tab, agent: caller.agent)
        }
        guard case .project(let window)? = noticeWindow else { return }
        flows.show(
            FlowNotice(
                windowID: window,
                agent: caller.agent,
                title: title,
                detail: place,
                flow: flow.slug,
                line: line,
                allowing: allowing,
                change: undo
            ),
            from: source
        )
    }

    private static func text(of error: FlowStoreError) -> String {
        switch error {
        case .noSuchFlow(let flow): "Drakkar has no flow \(flow)."
        case .noSuchLine(let flow, let line): "Flow \(flow) has no line \(line)."
        case .invalidLineID(let id): "\(id) is not a valid line id: use kebab-case."
        case .emptyName: "The name is empty."
        case .brokenManifest(let flow):
            "flow.json of flow \(flow) cannot be read; the user has to fix it in Settings › Flows first."
        case .writeFailed(let path, let reason): "Could not write \(path): \(reason)"
        case .changedSince(let flow, _): "Flow \(flow) changed meanwhile; read it again with flow_get."
        // The flow tools never change the files of a skill folder.
        case .invalidFilePath(let path): "\(path) cannot be a file of a skill."
        case .fileTaken(let path): "The skill already has \(path)."
        case .noSuchFile(_, let line, let path): "Skill \(line) has no file \(path)."
        }
    }
}

/// The words of a flow notice.
enum FlowChangeText {
    /// `<agent> <verb> a <kind> · <name>`: `<agent> added a check · swift test`,
    /// `<agent> changed a role · Reviewer`, `<agent> turned off a rule · Plan first`.
    static func lineTitle(
        _ line: FlowLine,
        previous: FlowLine?,
        agent: AgentKind,
        loading: any FlowLoadCommands
    ) -> String {
        guard let previous else { return title(agent, "added", line: line, loading: loading) }
        var switched = previous
        switched.enabled = line.enabled
        if switched == line {
            return title(agent, line.enabled ? "turned on" : "turned off", line: line, loading: loading)
        }
        return title(agent, "changed", line: line, loading: loading)
    }

    /// `<agent> <verb> a set · <name>`: `<agent> created a set · Planning`, `<agent> renamed a set · Plan`,
    /// `<agent> turned off a set · Planning`, `<agent> changed a set · Planning`.
    static func setTitle(_ set: FlowSet, previous: FlowSet?, agent: AgentKind) -> String {
        let verb: String
        if let previous {
            var renamed = previous
            renamed.name = set.name
            var switched = previous
            switched.enabled = set.enabled
            verb = renamed == set ? "renamed" : switched == set ? (set.enabled ? "turned on" : "turned off") : "changed"
        } else {
            verb = "created"
        }
        return "\(agent.name) \(verb) a set · \(set.name)"
    }

    /// `<agent> <verb> a <kind> · <name>` for `line`.
    static func title(_ agent: AgentKind, _ verb: String, line: FlowLine, loading: any FlowLoadCommands) -> String {
        "\(agent.name) \(verb) a \(noun(of: line)) · \(subject(of: line, loading: loading))"
    }

    /// Whether `title` shows all that an Allow of `line` approves, so its notice may offer Allow.
    ///
    /// Only a command on each message qualifies: its approval is the command alone, while a check's
    /// also holds its When, Tools, condition or role, which the title does not show. The command must
    /// be plain printable ASCII — no line break of any kind, no invisible or bidirectional character —
    /// and the title short enough never to be cut. Anything else is allowed in Settings › Flows, which
    /// shows all of it.
    static func showsAllItRuns(_ line: FlowLine, title: String) -> Bool {
        guard case .messageCommand(let command) = line.kind else { return false }
        let text = command.command.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && text.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
            && title.count <= noticeTitleLimit
    }

    /// The longest notice title that offers Allow, in characters.
    ///
    /// The title line is 276 pt of 13-point medium text; ASCII command text averages under 7 pt a
    /// character, so 38 usually fit. Wide letters (`mmm`, `WWW`) may not: the window measures the
    /// title too and leaves Allow out of one that would be cut (`NoticeView.titleFits`).
    static let noticeTitleLimit = 38

    /// The line's title, or its id without one.
    static func name(of line: FlowLine) -> String {
        line.title.isEmpty ? line.id : line.title
    }

    private static func noun(of line: FlowLine) -> String {
        switch line.kind {
        case .rule, .ruleWhenFits: "rule"
        case .skill: "skill"
        case .role: "role"
        case .roleDone, .messageCommand, .toolCheck, .finishCheck: "check"
        case .rawHook: "hook"
        case .plugin: "plugin"
        }
    }

    /// What a command line runs (`swift test`), else the line's title.
    private static func subject(of line: FlowLine, loading: any FlowLoadCommands) -> String {
        if case .rawHook = line.kind { return name(of: line) }
        return line.approvalText(inFlow: "", loading: loading) != nil ? FlowsPage.summary(of: line) : name(of: line)
    }
}
