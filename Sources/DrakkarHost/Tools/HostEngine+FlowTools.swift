import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The flow tools for the agents of a machine with no Mac of its own: they read the engine's copy of the Mac's flows,
// an agent reaching only its project's own flow, and a change is checked as the Mac checks it and then only proposed
// (`HostEngine.propose`): the Mac takes it as its agent's change, so what runs something waits for Allow there.
// Nothing changes in the copy meanwhile. This Mac's window answers its agents' flow tools itself.
extension HostEngine {
    /// What a flow tool that changes the flows asks for: nothing, as the flow is that way already, or a change.
    private enum FlowAsk {
        /// The answer of a change that changes nothing.
        case unchanged(JSONValue)
        /// The change, and what the answer tells of it.
        case change(FlowProposalChange, [String: JSONValue])
    }

    /// Runs flow tool `params.tool` for the agent `agent` placed in `place`.
    func answerFlowTool(_ params: AgentToolParams, at place: AgentWorkspace, agent: AgentKind) async
        -> AgentToolAnswer
    {
        let root = URL(filePath: place.project, directoryHint: .isDirectory)
        let assigned = await preferences.entry(for: root).flow
        // Re-check after await: the pane may have been forgotten or retired meanwhile, and a copy the Mac sent meanwhile
        // is the one to check by.
        guard toolPlace(of: params.agentID) == place else {
            return AgentToolAnswer(text: Self.unknownPane(params.agentID), isError: true)
        }
        guard let copy = flows.copy else { return AgentToolAnswer(text: FlowToolAnswers.noCopyYet, isError: true) }
        return runFlowTool(
            params,
            by: Self.flowToolAnswers(copy, assigned: assigned, reserved: adapters.reservedFlowNames),
            at: place,
            agent: agent
        )
    }

    /// Runs flow tool `params.tool` by `answers` for the agent `agent` placed in `place`.
    private func runFlowTool(
        _ params: AgentToolParams,
        by answers: FlowToolAnswers,
        at place: AgentWorkspace,
        agent: AgentKind
    ) -> AgentToolAnswer {
        let arguments = params.arguments
        do throws(FlowToolArgumentError) {
            let ask: FlowAsk
            switch params.tool {
            case FlowMCPTools.flowsList:
                return AgentToolAnswer(text: BacklogToolAnswers.text(of: answers.list(project: place.projectName)))
            case FlowMCPTools.flowGet:
                let flow = try answers.resolve(try FlowToolArguments.flow(arguments))
                return AgentToolAnswer(text: BacklogToolAnswers.text(of: answers.get(flow)))
            case FlowMCPTools.flowLineSave: ask = try Self.lineSave(arguments, answers)
            case FlowMCPTools.flowLineDelete: ask = try Self.lineDelete(arguments, answers)
            case FlowMCPTools.flowSave: ask = try Self.flowSave(arguments, answers)
            case FlowMCPTools.flowSetSave: ask = try Self.setSave(arguments, answers)
            default: return AgentToolAnswer(text: "Drakkar has no tool \(params.tool).", isError: true)
            }
            switch ask {
            case .unchanged(let answer):
                return AgentToolAnswer(text: BacklogToolAnswers.text(of: answer))
            case .change(let change, var answer):
                propose(change, by: agent, agentID: params.agentID)
                answer["waiting_for_mac"] = true
                answer["note"] = .string(FlowToolAnswers.waitsForMac)
                return AgentToolAnswer(text: BacklogToolAnswers.text(of: .object(answer)))
            }
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    /// What the flow tools answer and check by: the engine's copy of the Mac's flows, the project's own flow being the
    /// one it names, `assigned`, unless that is the default; no name of a line or set starts with a word of `reserved`.
    private static func flowToolAnswers(_ copy: FlowsCopy, assigned: String?, reserved: [String]) -> FlowToolAnswers {
        FlowToolAnswers(
            flows: copy.flows,
            defaultFlow: copy.flow(assigned: nil),
            projectFlow: copy.ownFlow(assigned: assigned),
            inScratch: false,
            awaiting: Set(copy.awaiting),
            reserved: reserved,
            // Only the agent of Scratch hears which projects chose a flow, and a server's has no flow tools.
            chosenBy: nil,
            shared: Set(copy.shared ?? []),
            // Without the transliteration of full Foundation, which a server's build lacks: the Mac's id of a title
            // in another script may differ.
            fold: { $0.lowercased() }
        )
    }

    private static func lineSave(_ arguments: [String: JSONValue], _ answers: FlowToolAnswers)
        throws(FlowToolArgumentError) -> FlowAsk
    {
        let parsed = try FlowLineArguments.parse(arguments).get()
        let flow = try answers.changeable(parsed.flow)
        let (line, existing) = try answers.line(parsed, in: flow)
        guard line != existing else { return .unchanged(FlowToolAnswers.unchanged(flow: flow.slug, "line", line.id)) }
        let answer: [String: JSONValue] = [
            "flow": .string(flow.slug), "line": .string(line.id), "created": .bool(existing == nil),
        ]
        return .change(.saveLine(flow: flow.slug, line: line), answer)
    }

    private static func lineDelete(_ arguments: [String: JSONValue], _ answers: FlowToolAnswers)
        throws(FlowToolArgumentError) -> FlowAsk
    {
        let flow = try answers.changeable(try FlowToolArguments.flow(arguments))
        let line = try FlowToolAnswers.lineToDelete(try FlowToolArguments.required("id", in: arguments), in: flow)
        return .change(
            .deleteLine(flow: flow.slug, id: line.id),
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

    private static func setSave(_ arguments: [String: JSONValue], _ answers: FlowToolAnswers)
        throws(FlowToolArgumentError) -> FlowAsk
    {
        let parsed = try FlowSetArguments.parse(arguments).get()
        let flow = try answers.changeable(parsed.flow)
        let existing = parsed.set.flatMap(flow.set(_:))
        let set = try answers.set(parsed, existing: existing, in: flow)
        guard set != existing else { return .unchanged(FlowToolAnswers.unchanged(flow: flow.slug, "set", set.id)) }
        let answer: [String: JSONValue] = [
            "flow": .string(flow.slug), "set": .string(set.id), "created": .bool(existing == nil),
        ]
        return .change(.saveSet(flow: flow.slug, set: set), answer)
    }
}
