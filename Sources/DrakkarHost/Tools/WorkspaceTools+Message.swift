import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceTools {
    func messageWorkspace(
        _ call: AgentToolCall,
        from caller: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) async -> AgentToolAnswer {
        let (arguments, sender) = (call.params.arguments, call.params.agentID)
        guard let name = Self.workspaceNamed(in: arguments) else {
            return AgentToolAnswer(text: WorkspaceToolAction.requiredName, isError: true)
        }
        func answer(_ answer: WorkspaceMessageAnswer) -> AgentToolAnswer {
            AgentToolAnswer(text: answer.text(of: name), isError: answer.isError)
        }
        let text = arguments["text"]?.stringValue?.trimming(.whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return answer(.noText) }
        guard text.count <= WorkspaceMessage.maxText else { return answer(.tooLong) }
        if project.workspaces(named: name).isEmpty,
            creating(name, in: project, rows: call.params.context.rows, on: engine) != nil
        {
            return answer(.gettingReady)
        }
        let target: ToolWorkspace
        switch WorkspaceToolAction.lookUp(name, in: project.places) {
        case .success(let found): target = found
        case .failure(let refusal): return AgentToolAnswer(text: refusal.message, isError: true)
        }
        guard target.key != caller.key else { return answer(.ownWorkspace) }
        // A workspace just made is in the count its creation queued.
        await engine.countWorkNow()
        if let creator = creator(of: caller, in: project, on: engine), creator.workspace.key == target.key {
            return answer(
                engine.send(text, to: .creator(ofWorkspace: caller.key), from: sender, in: caller.name)
            )
        }
        return answer(engine.send(text, to: .agent(ofWorkspace: target.key), from: sender, in: caller.name))
    }

    func creator(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        on engine: isolated some WorkspaceToolsEngine
    ) -> (agentID: String, workspace: ToolWorkspace)? {
        guard workspace.createdBy == .agent, !workspace.isMain,
            let creator = engine.creator(ofWorkspace: workspace.key), let place = engine.toolPlace(of: creator)
        else { return nil }
        return (creator, project.workspace(holding: URL(filePath: place.folder, directoryHint: .isDirectory)))
    }

    func creatorFacts(
        of workspace: ToolWorkspace,
        in project: ToolProject,
        for agentID: String,
        on engine: isolated some WorkspaceToolsEngine
    ) -> JSONValue? {
        guard let creator = creator(of: workspace, in: project, on: engine) else { return nil }
        var object: [String: JSONValue] = ["workspace": .string(creator.workspace.name)]
        if let address = engine.sessionAddress(among: [creator.agentID], from: agentID) {
            object.merge(WorkspaceToolFacts.session(address)) { _, session in session }
        }
        return .object(object)
    }
}
