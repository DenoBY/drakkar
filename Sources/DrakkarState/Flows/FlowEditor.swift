import DrakkarCore
import DrakkarServices
import Foundation

/// `✻ Edit with claude` on Settings › Flows: an agent tab that talks the flow through with the user.
///
/// Nothing here is tied to one agent but the start of the tab: the button, the tab and the line
/// under the flow's head take the agent's mark and name, so another agent can be offered later.
package enum FlowEditor {
    /// The agent the button opens; Drakkar runs only claude for now.
    package static let agent = AgentKind.claude

    /// The first message of the tab.
    package static func prompt(flowName: String) -> String {
        "Help me change the Drakkar flow “\(flowName)”: show what it has now and ask what I want to change."
    }

    /// The tab's title.
    package static func tabTitle(flowName: String) -> String {
        "flow: \(flowName)"
    }

    /// The button's label after the agent's mark: `Edit with claude`.
    package static func buttonTitle(agent: AgentKind) -> String {
        "Edit with \(agent.name)"
    }
}

extension ProjectStore {
    /// Opens a new `agent` tab in the main checkout that starts by asking how to change flow `flowName`.
    ///
    /// It is an ordinary agent pane: it changes the flow through Drakkar's flow tools as its own agent.
    ///
    /// - Returns: The new tab.
    @discardableResult
    package func startFlowEditor(flowName: String, agent: AgentKind = FlowEditor.agent) -> TabModel {
        mode = .workspaces
        let start: ClaudeStart? =
            agent == .claude ? .request(sessionID: UUID(), prompt: FlowEditor.prompt(flowName: flowName)) : nil
        let tab = addTab(in: main.path, kind: agent, start: start)
        tab.rename(FlowEditor.tabTitle(flowName: flowName))
        return tab
    }
}

extension AppStore {
    /// True while a window shows a project: Edit with the agent and Install in terminal need one.
    package var hasProjectWindow: Bool {
        windows.contains { !$0.projects.isEmpty }
    }
}
