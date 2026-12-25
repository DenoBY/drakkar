import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The flow tools of the machine's agents, read over the engine's copy of the Mac's flows.
///
/// An agent of a project reaches only its project's own flow, the agent of this Mac's Scratch every flow. A change is
/// checked as the Mac checks it.
/// For this Mac's window, which tells what only it knows (`PaneToolFacts.flow`, `ScratchToolFacts.flow`), the answer
/// carries the change, which the window applies as its agent's and answers with what it did. An agent's own call to
/// `/mcp`, on a machine with no Mac of its own, only proposes it (`EngineFlows.propose`): the Mac takes it as its
/// agent's change, so what runs something waits for Allow there. Nothing changes in the copy meanwhile.
struct FlowTools {
    static var names: Set<String> { FlowMCPTools.names }

    /// What a flow tool that changes the flows asks for: nothing, as the flow is that way already, or a change.
    private enum FlowAsk {
        /// The answer of a change that changes nothing.
        case unchanged(JSONValue)
        /// The change, and what the answer tells of it.
        case change(FlowProposalChange, [String: JSONValue])
    }

    func answer(_ call: AgentToolCall, on engine: isolated some FlowToolsEngine) async -> AgentToolAnswer {
        let agentAsEngineSawIt = engine.agentKind(ofPane: call.params.agentID) ?? call.agent
        return await answer(call.params, at: call.place, agent: agentAsEngineSawIt, on: engine)
    }

    /// Runs flow tool `params.tool` for the agent `agent` placed in `place`, `nil` for the agent of the Scratch of
    /// this Mac's window.
    func answer(
        _ params: AgentToolParams,
        at place: AgentWorkspace?,
        agent: AgentKind,
        on engine: isolated some FlowToolsEngine
    ) async -> AgentToolAnswer {
        let assigned: String?
        if let place {
            let project = URL(filePath: place.project, directoryHint: .isDirectory)
            assigned = await engine.preferences.entry(for: project).flow
            // Re-check after await: the pane may have been forgotten or retired meanwhile, and a copy the Mac sent
            // meanwhile is the one to check by.
            guard engine.toolPlace(of: params.agentID) == place else {
                return AgentToolAnswer(text: DrakkarMCPTools.noPane(params.agentID), isError: true)
            }
        } else {
            assigned = nil
        }
        guard let copy = engine.flowsCopy else {
            return AgentToolAnswer(text: FlowToolAnswers.noCopyYet, isError: true)
        }
        let scratch: [String: [String]]? =
            if case .scratch(.flow(let chosenBy)) = params.context { chosenBy } else { nil }
        let answers = Self.flowToolAnswers(
            copy,
            assigned: assigned,
            agents: engine.adapters.agents,
            scratch: scratch,
            fold: engine.foldTitle
        )
        return run(params, by: answers, at: place, agent: agent, on: engine)
    }

    /// Runs flow tool `params.tool` by `answers` for the agent `agent` placed in `place`.
    private func run(
        _ params: AgentToolParams,
        by answers: FlowToolAnswers,
        at place: AgentWorkspace?,
        agent: AgentKind,
        on engine: isolated some FlowToolsEngine
    ) -> AgentToolAnswer {
        let arguments = params.arguments
        do throws(FlowToolArgumentError) {
            let ask: FlowAsk
            switch params.tool {
            case FlowMCPTools.flowsList:
                return AgentToolAnswer(text: BacklogToolAnswers.text(of: answers.list(project: place?.projectName)))
            case FlowMCPTools.flowGet:
                let flow = try answers.resolve(try FlowToolArguments.flow(arguments))
                return AgentToolAnswer(text: BacklogToolAnswers.text(of: answers.get(flow)))
            case FlowMCPTools.flowFileSave: ask = try Self.fileSave(arguments, answers, after: engine.flowChangesForMac)
            case FlowMCPTools.flowFileDelete:
                ask = try Self.fileDelete(arguments, answers, after: engine.flowChangesForMac)
            case FlowMCPTools.flowSave: ask = try Self.flowSave(arguments, answers)
            case FlowMCPTools.flowGroupSave: ask = try Self.groupSave(arguments, answers)
            default:
                if let replacement = FlowMCPTools.replaced[params.tool] {
                    return AgentToolAnswer(text: FlowMCPTools.replacedBy(replacement), isError: true)
                }
                return AgentToolAnswer(text: DrakkarMCPTools.noTool(params.tool), isError: true)
            }
            return answer(of: ask, params, agent: agent, on: engine)
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    /// The answer of `ask`: for this Mac's window the change it applies, else the change proposed to the Mac.
    private func answer(
        of ask: FlowAsk,
        _ params: AgentToolParams,
        agent: AgentKind,
        on engine: isolated some FlowToolsEngine
    ) -> AgentToolAnswer {
        switch ask {
        case .unchanged(let answer):
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: answer))
        case .change(let change, let answer) where Self.windowApplies(params.context):
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(answer)), flow: change)
        case .change(let change, var answer):
            _ = engine.propose(change, by: agent, agentID: params.agentID)
            answer["waiting_for_mac"] = true
            answer["note"] = .string(FlowToolAnswers.waitsForMac)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(answer)))
        }
    }

    /// Whether the window that asks applies the change itself: it told its facts of the flow call.
    private static func windowApplies(_ context: ToolContext) -> Bool {
        switch context {
        case .pane(.flow), .scratch(.flow): true
        default: false
        }
    }

    /// What the flow tools answer and check by: the engine's copy of the Mac's flows, the project's own flow being the
    /// one it names, `assigned`, unless that is the default; `agents` are those a flow may have a folder for, and `fold`
    /// makes the id of a new group. `scratch` names the projects that chose each flow for the agent of
    /// Scratch, which reaches every flow; `nil` for an agent of a project.
    private static func flowToolAnswers(
        _ copy: FlowsCopy,
        assigned: String?,
        agents: AgentDefinitions,
        scratch: [String: [String]]?,
        fold: @escaping @Sendable (String) -> String
    ) -> FlowToolAnswers {
        FlowToolAnswers(
            flows: copy.flows,
            defaultFlow: copy.flow(assigned: nil),
            projectFlow: copy.ownFlow(assigned: assigned),
            inScratch: scratch != nil,
            awaiting: Set(copy.awaiting),
            reserved: agents.reservedFlowNames,
            agents: agents.flowAgents,
            loading: agents.flowLoadCommands,
            // Only the agent of Scratch hears which projects chose a flow, and only this Mac's has one.
            chosenBy: scratch,
            shared: Set(copy.shared ?? []),
            requests: copy.requests ?? [],
            fold: fold
        )
    }

    /// `flow` as the changes that wait for the Mac leave its files and groups.
    ///
    /// With the Mac away an agent still writes new hooks file by file: a script goes to hooks only `waiting` has.
    private static func flow(_ flow: Flow, after waiting: [FlowProposalChange], _ answers: FlowToolAnswers) -> Flow {
        var flow = flow
        for change in waiting {
            switch change {
            case .saveFile(flow.slug, let file):
                guard let line = try? answers.line(file, in: flow).line else { continue }
                flow.put(line)
            case .deleteFile(flow.slug, let path):
                guard let (line, left) = try? answers.deletion(of: path, in: flow) else { continue }
                flow.lines.removeAll { $0.id == line.id }
                if let left { flow.put(left) }
            case .saveGroup(flow.slug, let group):
                flow.put(group)
            default: continue
            }
        }
        return flow
    }

    private static func fileSave(
        _ arguments: [String: JSONValue],
        _ answers: FlowToolAnswers,
        after waiting: [FlowProposalChange]
    ) throws(FlowToolArgumentError) -> FlowAsk {
        let parsed = try FlowFileArguments.parse(arguments).get()
        let flow = Self.flow(try answers.changeable(parsed.flow), after: waiting, answers)
        let (line, existing) = try answers.line(parsed, in: flow)
        guard line != existing else { return .unchanged(FlowToolAnswers.unchanged(flow: flow.slug, "line", line.id)) }
        let answer: [String: JSONValue] = [
            "flow": .string(flow.slug), "line": .string(line.id), "created": .bool(existing == nil),
        ]
        return .change(.saveFile(flow: flow.slug, file: parsed), answer)
    }

    private static func fileDelete(
        _ arguments: [String: JSONValue],
        _ answers: FlowToolAnswers,
        after waiting: [FlowProposalChange]
    ) throws(FlowToolArgumentError) -> FlowAsk {
        let named = try answers.changeable(try FlowToolArguments.flow(arguments))
        let flow = Self.flow(named, after: waiting, answers)
        let path = try FlowToolArguments.required("path", in: arguments)
        let line = try answers.deletion(of: path, in: flow).line
        return .change(
            .deleteFile(flow: flow.slug, path: path),
            ["flow": .string(flow.slug), "line": .string(line.id)]
        )
    }

    private static func flowSave(_ arguments: [String: JSONValue], _ answers: FlowToolAnswers)
        throws(FlowToolArgumentError) -> FlowAsk
    {
        let parsed = try FlowSaveArguments.parse(arguments).get()
        let name: JSONValue = .string(parsed.name)
        // `flow_save` without `flow` creates, so only rename and duplicate name one.
        switch parsed.action {
        case .create:
            try answers.checkCreate()
            return .change(.createFlow(name: parsed.name), ["name": name, "this_project": true])
        case .rename:
            let flow = try answers.changeable(parsed.flow)
            return .change(.renameFlow(flow: flow.slug, name: parsed.name), ["flow": .string(flow.slug), "name": name])
        case .duplicate:
            let flow = try answers.changeable(parsed.flow)
            let change = FlowProposalChange.duplicateFlow(flow: flow.slug, name: parsed.name)
            let answer: [String: JSONValue] = [
                "flow": .string(flow.slug), "name": name, "copy": .string(FlowToolAnswers.duplicateNote),
            ]
            return .change(change, answer)
        }
    }

    private static func groupSave(_ arguments: [String: JSONValue], _ answers: FlowToolAnswers)
        throws(FlowToolArgumentError) -> FlowAsk
    {
        let parsed = try FlowGroupArguments.parse(arguments).get()
        let flow = try answers.changeable(parsed.flow)
        let existing = parsed.group.flatMap(flow.group(_:))
        let group = try answers.group(parsed, existing: existing, in: flow)
        guard group != existing else {
            return .unchanged(FlowToolAnswers.unchanged(flow: flow.slug, "group", group.id))
        }
        let answer: [String: JSONValue] = [
            "flow": .string(flow.slug), "group": .string(group.id), "created": .bool(existing == nil),
        ]
        return .change(.saveGroup(flow: flow.slug, group: group), answer)
    }
}
