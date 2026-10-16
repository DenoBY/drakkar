import DrakkarCore
import DrakkarServices
import Foundation

/// Answers the flow tools of Drakkar's MCP server (`FlowMCPTools`).
///
/// The caller is only the pane named by `X-Drakkar-Agent` (`AppStore.place(ofAgent:)`); an unknown
/// pane gets an error result. "This project" is that pane's project. Every save goes through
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
        let project: ProjectStore
        let tab: TabModel
        /// The pane's agent, as its tab shows it; changes and notices name it.
        let agent: AgentKind
        var root: URL { project.project.root }
    }

    /// Runs flow tool `tool` for the agent in pane `agentID`.
    func call(tool: String, arguments: [String: LSPAny], agentID: String) async -> MCPToolResult {
        guard let app, let place = app.place(ofAgent: agentID) else {
            return .error("Drakkar has no pane \(agentID); this agent cannot use Drakkar's tools.")
        }
        guard app.flows.isLoaded else { return .error("Drakkar is still reading the flows. Try again in a moment.") }
        let caller = Caller(project: place.project, tab: place.tab, agent: place.pane.kind)
        do {
            return try await run(tool, arguments, for: caller)
        } catch {
            return .error(error.message)
        }
    }

    private func run(_ tool: String, _ arguments: [String: LSPAny], for caller: Caller)
        async
        throws(FlowToolArgumentError) -> MCPToolResult
    {
        switch tool {
        case FlowMCPTools.flowsList: return MCPToolResult(text: AgentWorkspaceBroker.text(of: list(for: caller)))
        case FlowMCPTools.flowGet: return try get(arguments, for: caller)
        case FlowMCPTools.flowLineSave: return try await saveLine(arguments, for: caller)
        case FlowMCPTools.flowLineDelete: return try await deleteLine(arguments, for: caller)
        case FlowMCPTools.flowSave: return try await saveFlow(arguments, for: caller)
        case FlowMCPTools.flowSetDefault: return try await setDefault(arguments, for: caller)
        case FlowMCPTools.projectFlowSet: return try await setProjectFlow(arguments, for: caller)
        default: throw FlowToolArgumentError("Drakkar has no tool \(tool).")
        }
    }

    private var flows: FlowsStore? { app?.flows }

    // MARK: - Reading

    private func list(for caller: Caller) -> LSPAny {
        guard let flows else { return [:] }
        let current = flows.flow(forProject: caller.root)?.slug
        let items: [LSPAny] = flows.flows.map { flow in
            [
                "flow": .string(flow.slug),
                "name": .string(flow.name),
                "default": .bool(flow.slug == flows.defaultFlow?.slug),
                "this_project": .bool(flow.slug == current),
                "lines": .number(Double(flow.lines.count)),
                "chosen_by": .array(flows.projectNames(following: flow.slug).map(LSPAny.string)),
            ]
        }
        return ["flows": .array(items), "project": .string(caller.project.project.name)]
    }

    private func get(_ arguments: [String: LSPAny], for caller: Caller) throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let flow = try resolve(try FlowToolArguments.flow(arguments), for: caller)
        guard let flows else { throw FlowToolArgumentError(Self.noFlows) }
        let lines: [LSPAny] = flow.lines.map { line in
            var object: [String: LSPAny] = ["id": .string(line.id)]
            let (header, text) = FlowFile.fields(of: line)
            for (key, value) in header {
                switch key {
                case "enabled": object[key] = .bool(line.enabled)
                case "time-limit": object[key] = .number(Double(value) ?? 0)
                default: object[key] = .string(value)
                }
            }
            if !text.isEmpty { object["text"] = .string(text) }
            if flows.isAwaitingApproval(line.id, in: flow.slug) { object["waiting_for_allow"] = true }
            return .object(object)
        }
        let json: LSPAny = [
            "flow": .string(flow.slug),
            "name": .string(flow.name),
            "default": .bool(flow.slug == flows.defaultFlow?.slug),
            "this_project": .bool(flow.slug == flows.flow(forProject: caller.root)?.slug),
            "chosen_by": .array(flows.projectNames(following: flow.slug).map(LSPAny.string)),
            "lines": .array(lines),
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    // MARK: - Lines

    private func saveLine(_ arguments: [String: LSPAny], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let parsed: FlowLineArguments
        switch FlowLineArguments.parse(arguments) {
        case .success(let value): parsed = value
        case .failure(let error): throw error
        }
        let flow = try resolve(parsed.flow, for: caller)
        let existing = parsed.id.flatMap(flow.line(_:))
        let id: String
        if let given = parsed.id {
            guard FlowSlug.isValid(given) else {
                throw FlowToolArgumentError("`id` must be kebab-case, such as run-tests.")
            }
            id = given
        } else {
            guard let title = parsed.fields["title"], !title.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw FlowToolArgumentError("`title` is required for a new line: its id comes from it.")
            }
            id = FlowSlug.make(from: title, taken: Set(flow.lines.map(\.id)), fallback: parsed.fields["kind"] ?? "line")
        }
        let line = try parsed.line(id: id, replacing: existing)
        guard line != existing else {
            return MCPToolResult(
                text: AgentWorkspaceBroker.text(of: [
                    "flow": .string(flow.slug), "line": .string(id), "note": "Nothing changed.",
                ])
            )
        }
        guard let flows else { throw FlowToolArgumentError(Self.noFlows) }
        do {
            try await flows.saveLine(line, in: flow.slug, approvedByUser: false, changedBy: caller.agent)
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
        let waiting = flows.isAwaitingApproval(id, in: flow.slug)
        let undo = flows.remember(.line(flow: flow.slug, id: id, previous: existing), by: caller.agent)
        let title = FlowChangeText.lineTitle(
            line,
            previous: existing,
            flow: flow,
            waiting: waiting,
            agent: caller.agent
        )
        notify(title, flow: flow, line: id, waiting: waiting, undo: undo, for: caller)
        let note =
            waiting
            ? "Saved, but it runs a command, so it waits for the user's Allow in Drakkar and does not run until then. "
                + "Tell the user to click Allow on the notice or in Settings › Flows."
            : "Saved. Sessions in projects on this flow follow it; Always rules from their next start."
        let json: LSPAny = [
            "flow": .string(flow.slug),
            "line": .string(id),
            "created": .bool(existing == nil),
            "waiting_for_allow": .bool(waiting),
            "note": .string(note),
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    private func deleteLine(_ arguments: [String: LSPAny], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let flow = try resolve(try FlowToolArguments.flow(arguments), for: caller)
        let id = try FlowToolArguments.required("id", in: arguments)
        guard let line = flow.line(id) else {
            throw FlowToolArgumentError("Flow \(flow.slug) has no line \(id); flow_get lists its lines.")
        }
        guard let flows else { throw FlowToolArgumentError(Self.noFlows) }
        do {
            try await flows.deleteLine(id, in: flow.slug)
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
        let undo = flows.remember(.line(flow: flow.slug, id: id, previous: line), by: caller.agent)
        notify("\(flow.name) · \(FlowChangeText.name(of: line)) removed", flow: flow, undo: undo, for: caller)
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: ["flow": .string(flow.slug), "deleted": .string(id)]))
    }

    // MARK: - Flows

    private func saveFlow(_ arguments: [String: LSPAny], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let parsed: FlowSaveArguments
        switch FlowSaveArguments.parse(arguments) {
        case .success(let value): parsed = value
        case .failure(let error): throw error
        }
        guard let flows else { throw FlowToolArgumentError(Self.noFlows) }
        // `flow_save` without `flow` creates, so only rename and duplicate name one.
        let source = parsed.action == .create ? nil : try resolve(parsed.flow, for: caller)
        let slug: String
        let title: String
        let undo: UUID
        do {
            switch (parsed.action, source) {
            case (.rename, let source?):
                slug = source.slug
                try await flows.renameFlow(slug, to: parsed.name)
                undo = flows.remember(.renamedFlow(slug, previous: source.name), by: caller.agent)
                title = "\(parsed.name) · renamed from \(source.name)"
            case (.duplicate, let source?):
                slug = try await flows.duplicateFlow(source.slug, named: parsed.name)
                undo = flows.remember(.createdFlow(slug), by: caller.agent)
                title = "New flow · \(parsed.name)"
            default:
                slug = try await flows.createFlow(named: parsed.name)
                undo = flows.remember(.createdFlow(slug), by: caller.agent)
                title = "New flow · \(parsed.name)"
            }
        } catch {
            throw FlowToolArgumentError(Self.text(of: error))
        }
        guard let flow = flows.flow(slug) else { throw FlowToolArgumentError(Self.noFlows) }
        notify(title, flow: flow, undo: undo, for: caller)
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: ["flow": .string(slug), "name": .string(flow.name)]))
    }

    private func setDefault(_ arguments: [String: LSPAny], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let flow = try resolve(try FlowToolArguments.required("flow", in: arguments), for: caller)
        guard let flows, let app else { throw FlowToolArgumentError(Self.noFlows) }
        let previous = app.settings.defaultFlow
        guard flows.defaultFlow?.slug != flow.slug else {
            return MCPToolResult(
                text: AgentWorkspaceBroker.text(of: ["default": .string(flow.slug), "note": "Nothing changed."])
            )
        }
        await flows.setDefaultFlow(flow.slug)
        let undo = flows.remember(.defaultFlow(previous: previous), by: caller.agent)
        notify("\(flow.name) · now the default flow", flow: flow, undo: undo, for: caller)
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: ["default": .string(flow.slug)]))
    }

    private func setProjectFlow(_ arguments: [String: LSPAny], for caller: Caller) async throws(FlowToolArgumentError)
        -> MCPToolResult
    {
        let reference = try FlowToolArguments.required("flow", in: arguments)
        guard let flows else { throw FlowToolArgumentError(Self.noFlows) }
        let target: String? =
            reference.lowercased() == "default" && flows.flow(reference) == nil
            ? nil : try resolve(reference, for: caller).slug
        let previous = flows.assignedFlow(forProject: caller.root)
        guard previous != target else {
            return MCPToolResult(
                text: AgentWorkspaceBroker.text(of: ["flow": .string(target ?? "default"), "note": "Nothing changed."])
            )
        }
        flows.setFlow(target, forProject: caller.root)
        let undo = flows.remember(.projectFlow(root: caller.root, previous: previous), by: caller.agent)
        let project = caller.project.project.name
        guard let flow = flows.flow(forProject: caller.root) else { throw FlowToolArgumentError(Self.noFlows) }
        let title = target == nil ? "\(project) · back to the default flow" : "\(flow.name) · now used in \(project)"
        notify(title, flow: flow, undo: undo, for: caller)
        let json: LSPAny = [
            "project": .string(project),
            "flow": .string(flow.slug),
            "note": "Agent sessions started in this project from now on follow it.",
        ]
        return MCPToolResult(text: AgentWorkspaceBroker.text(of: json))
    }

    // MARK: - Helpers

    /// The flow named by `reference` (slug, then name in any case), or the caller's project flow for `nil`.
    private func resolve(_ reference: String?, for caller: Caller) throws(FlowToolArgumentError) -> Flow {
        guard let flows, !flows.flows.isEmpty else { throw FlowToolArgumentError(Self.noFlows) }
        guard let reference else {
            guard let flow = flows.flow(forProject: caller.root) else { throw FlowToolArgumentError(Self.noFlows) }
            return flow
        }
        if let flow = flows.flow(reference) { return flow }
        if let flow = flows.flows.first(where: { $0.name.caseInsensitiveCompare(reference) == .orderedSame }) {
            return flow
        }
        let names = flows.flows.map { "\($0.slug) (\($0.name))" }.joined(separator: ", ")
        throw FlowToolArgumentError("Drakkar has no flow \(reference). Flows: \(names).")
    }

    private func notify(
        _ title: String,
        flow: Flow,
        line: String? = nil,
        waiting: Bool = false,
        undo: UUID,
        for caller: Caller
    ) {
        guard let app, let flows, let window = app.window(of: caller.project) else { return }
        let place = "\(caller.agent.name) in \(caller.project.project.name) · \(caller.project.title(of: caller.tab))"
        flows.show(
            FlowNotice(
                windowID: window.id,
                agent: caller.agent,
                title: title,
                detail: waiting ? "\(flow.name) · waits for you · \(place)" : place,
                flow: flow.slug,
                line: line,
                awaitsAllow: waiting,
                change: undo
            )
        )
    }

    private static let noFlows = "Drakkar has no flows to change."

    private static func text(of error: FlowStoreError) -> String {
        switch error {
        case .noSuchFlow(let flow): "Drakkar has no flow \(flow)."
        case .noSuchLine(let flow, let line): "Flow \(flow) has no line \(line)."
        case .invalidLineID(let id): "\(id) is not a valid line id: use kebab-case."
        case .emptyName: "The name is empty."
        case .brokenManifest(let flow):
            "flow.json of flow \(flow) cannot be read; the user has to fix it in Settings › Flows first."
        case .writeFailed(let path, let reason): "Could not write \(path): \(reason)"
        }
    }
}

/// The words of a flow notice.
enum FlowChangeText {
    /// `claude added a check · swift test`, `Strict review · Reviewer now on Opus`.
    static func lineTitle(_ line: FlowLine, previous: FlowLine?, flow: Flow, waiting: Bool, agent: AgentKind)
        -> String
    {
        guard let previous else { return "\(agent.name) added a \(noun(of: line)) · \(subject(of: line))" }
        if waiting { return "\(agent.name) changed a \(noun(of: line)) · \(subject(of: line))" }
        return "\(flow.name) · \(change(from: previous, to: line))"
    }

    /// The line's title, or its id without one.
    static func name(of line: FlowLine) -> String {
        line.title.isEmpty ? line.id : line.title
    }

    private static func change(from previous: FlowLine, to line: FlowLine) -> String {
        var switched = previous
        switched.enabled = line.enabled
        if switched == line { return "\(name(of: line)) turned \(line.enabled ? "on" : "off")" }
        if case .role(var role) = previous.kind, case .role(let new) = line.kind, role.model != new.model {
            role.model = new.model
            var remodelled = previous
            remodelled.kind = .role(role)
            if remodelled == line {
                let model = new.model == .sameAsMain ? "the main model" : FlowsPage.modelName(new.model)
                return "\(name(of: line)) now on \(model)"
            }
        }
        return "\(name(of: line)) changed"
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
    private static func subject(of line: FlowLine) -> String {
        if case .rawHook = line.kind { return name(of: line) }
        return line.approvalText(inFlow: "") != nil ? FlowsPage.summary(of: line) : name(of: line)
    }
}
