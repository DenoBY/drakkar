import DrakkarModel
import Foundation

/// Who calls Drakkar's tools: the agent of a project's pane, or the agent of Scratch, which is in no project.
///
/// It comes only from the pane `X-Drakkar-Agent` names (SEC-5); Inbox sessions, whose panes are in no project either,
/// have no Drakkar server to call and count as unknown.
enum AgentToolCaller {
    case project(AppStore.AgentPlace)
    case scratch(PaneModel)

    /// The caller's agent.
    var agent: AgentKind {
        switch self {
        case .project(let place): place.pane.kind
        case .scratch(let pane): pane.kind
        }
    }

    /// True for the agent of a retired pane: it is stopped with its folder going and may not act.
    var isRetired: Bool {
        if case .project(let place) = self { place.pane.retirement != nil } else { false }
    }
}

extension AppStore {
    /// Finds who calls Drakkar's tools.
    ///
    /// - Parameter agentID: The pane id from `X-Drakkar-Agent`.
    /// - Returns: The caller, `nil` for a pane Drakkar does not know: it gets an error.
    func toolCaller(ofAgent agentID: String) -> AgentToolCaller? {
        if let place = place(ofAgent: agentID) { return .project(place) }
        if let pane = scratch.pane, pane.agentID == agentID { return .scratch(pane) }
        return nil
    }

    /// Finds a project of Drakkar's list for the agent of Scratch, which names it by name or by folder.
    ///
    /// - Parameter reference: The project's name, in any case, or its folder.
    /// - Returns: The project, or the refusal to give the agent.
    func listedProject(_ reference: String) -> Result<Project, ToolProjectRefusal> {
        let folder = reference.hasPrefix("/") ? PathKey.normalized(URL(filePath: reference)) : nil
        let named = knownProjects.filter { project in
            project.name.caseInsensitiveCompare(reference) == .orderedSame
                || PathKey.normalized(project.root) == folder
        }
        guard named.count == 1 else {
            guard named.isEmpty else {
                let folders = named.map { $0.root.path(percentEncoded: false) }.joined(separator: ", ")
                return .failure(ToolProjectRefusal(message: "\(reference) names several projects: \(folders)."))
            }
            return .failure(ToolProjectRefusal(message: "Drakkar has no project \(reference). \(listedProjectsLine)"))
        }
        return .success(named[0])
    }

    /// The names of the projects on Drakkar's list, as a sentence for the agent of Scratch.
    var listedProjectsLine: String {
        let names = knownProjects.map(\.name)
        return names.isEmpty
            ? "Drakkar's list of projects is empty." : "The projects: \(names.joined(separator: ", "))."
    }
}

/// Why a project named to a tool can't be used.
struct ToolProjectRefusal: Error {
    let message: String
}
