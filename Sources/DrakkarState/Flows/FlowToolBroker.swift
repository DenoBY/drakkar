import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Answers the flow tools of Drakkar's MCP server (`FlowMCPTools`) to this Mac's agents by asking this Mac's host.
///
/// The caller is only the pane named by `X-Drakkar-Agent` (``AppStore/toolCaller(ofAgent:)``); an unknown or retired
/// pane gets an error result. The host reads and checks over its copy of the flows, which the window first waits to
/// reach it, told what only the window knows (`FlowToolFacts`): whether the caller is the agent of Scratch, which
/// reaches every flow, the flow its project names, and the projects that chose each flow. A change the host checked
/// the window applies as its agent's (``FlowsStore/applyAgentChange(_:by:scope:)``), so a line that runs something
/// waits for the user's Allow, and answers with what it did. Nothing here runs git or touches files outside the flows
/// (SEC-5).
@MainActor
final class FlowToolBroker {
    weak var app: AppStore?

    init(app: AppStore) {
        self.app = app
    }

    /// Runs flow tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: JSONValue], agentID: String) async -> MCPToolResult {
        guard let app, app.toolCaller(ofAgent: agentID) != nil else { return .error(Self.unknownPane(agentID)) }
        guard app.flows.isLoaded else { return .error("Drakkar is still reading the flows. Try again in a moment.") }
        let flows = app.flows
        await flows.sentToThisMac()
        // Re-check after await: the pane may have gone meanwhile.
        guard let caller = app.toolCaller(ofAgent: agentID) else { return .error(Self.unknownPane(agentID)) }
        let root = Self.root(of: caller)
        let facts = FlowToolFacts(
            inScratch: root == nil,
            assigned: root.flatMap(flows.assignedFlow(forProject:)),
            chosenBy: root == nil ? Self.chosenBy(in: flows) : nil
        )
        let answer: AgentToolAnswer
        switch await app.runInHost(tool, arguments: arguments, agentID: agentID, flow: facts) {
        case .success(let answered): answer = answered
        case .failure(let error): return .error(AppStore.hostToolFailure(tool, error, check: FlowMCPTools.flowGet))
        }
        guard let change = answer.flow else { return answer.result }
        // Re-check after await: the pane may have gone, or moved to another project, while the host checked the change.
        guard let caller = app.toolCaller(ofAgent: agentID), Self.root(of: caller) == root else {
            return .error(Self.unknownPane(agentID))
        }
        let author = FlowChangeAuthor(agent: caller.agent, agentID: agentID, host: .thisMac)
        let scope =
            root.map { ProposalScope.project(root: $0, own: flows.ownFlow(forProject: $0)?.slug) } ?? .everything
        do throws(FlowProposalRefusal) {
            let applied = try await flows.applyAgentChange(change, by: author, scope: scope)
            return MCPToolResult(text: BacklogToolAnswers.text(of: applied.answer(inProject: root != nil)))
        } catch {
            return .error(error.failure.map(Self.text(of:)) ?? "Drakkar did not change the flows: \(error.reason).")
        }
    }

    /// The root of the caller's project, `nil` in Scratch.
    private static func root(of caller: AgentToolCaller) -> URL? {
        guard case .project(let place) = caller else { return nil }
        return place.project.project.root
    }

    /// The names of the projects that chose each flow, by its slug.
    private static func chosenBy(in flows: FlowsStore) -> [String: [String]] {
        Dictionary(flows.flows.map { ($0.slug, flows.projectNames(following: $0.slug)) }) { first, _ in first }
    }

    private static func unknownPane(_ agentID: String) -> String {
        "Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools."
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
