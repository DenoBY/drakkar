import DrakkarCore
import DrakkarServices
import Foundation

/// What `✻ Edit with claude` talks through: a flow, or a line or set of it.
package struct FlowEditTarget: Sendable, Hashable {
    /// A line or set of the flow, by id with the name the page shows.
    package enum Item: Sendable, Hashable {
        case line(id: String, title: String)
        case set(id: String, name: String)
    }

    package var flowName: String
    /// `nil` for the whole flow.
    package var item: Item?

    package init(flowName: String, item: Item? = nil) {
        self.flowName = flowName
        self.item = item
    }
}

/// `✻ Edit with claude` on Settings › Flows: an agent tab that talks the flow through with the user.
///
/// Nothing here is tied to one agent but the start of the tab: the button, the tab and the line
/// under the flow's head take the agent's mark and name, so another agent can be offered later.
package enum FlowEditor {
    /// The agent the button opens; Drakkar runs only claude for now.
    package static let agent = AgentKind.claude

    /// The first message of the tab.
    package static func prompt(_ target: FlowEditTarget) -> String {
        let subject =
            switch target.item {
            case nil: "the Drakkar flow “\(target.flowName)”"
            case .line(let id, let title):
                "the line “\(title.isEmpty ? id : title)” (\(id)) of the Drakkar flow “\(target.flowName)”"
            case .set(let id, let name):
                "the set “\(name.isEmpty ? id : name)” (\(id)) of the Drakkar flow “\(target.flowName)”"
            }
        return "Help me change \(subject): show what it has now and ask what I want to change."
    }

    /// The tab's title: `flow: Mine`, `flow: Mine › Run swift test`.
    package static func tabTitle(_ target: FlowEditTarget) -> String {
        switch target.item {
        case nil: "flow: \(target.flowName)"
        case .line(let id, let title): "flow: \(target.flowName) › \(title.isEmpty ? id : title)"
        case .set(let id, let name): "flow: \(target.flowName) › \(name.isEmpty ? id : name)"
        }
    }

    /// The button's label after the agent's mark: `Edit with claude`.
    package static func buttonTitle(agent: AgentKind) -> String {
        "Edit with \(agent.name)"
    }
}

extension ProjectStore {
    /// Opens a new `agent` tab in the main checkout that starts by asking how to change `target`.
    ///
    /// It is an ordinary agent pane: it changes the flow through Drakkar's flow tools as its own agent.
    ///
    /// - Returns: The new tab.
    @discardableResult
    package func startFlowEditor(_ target: FlowEditTarget, agent: AgentKind = FlowEditor.agent) -> TabModel {
        mode = .workspaces
        let start: ClaudeStart? =
            agent == .claude ? .request(sessionID: UUID(), prompt: FlowEditor.prompt(target)) : nil
        let tab = addTab(in: main.path, kind: agent, start: start)
        tab.rename(FlowEditor.tabTitle(target))
        return tab
    }
}

extension AppStore {
    /// True while a window shows a project: Edit with the agent and Install in terminal need one.
    package var hasProjectWindow: Bool {
        windows.contains { !$0.projects.isEmpty }
    }
}
