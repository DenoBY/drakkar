#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What Drakkar's MCP server tells the agent of Scratch, away from every project, when the agent's MCP client starts:
/// what its tools reach on its machine.
package struct ScratchToolInstructions: Sendable, Hashable {
    /// The machine the agent runs on.
    package var machine: AutomationToolMachine
    /// True when the agent has the automation tools.
    package var hasAutomationTools: Bool
    /// True when the agent has the connection tools.
    package var hasConnectionTools: Bool
    /// True when the agent reaches the flows and the backlog of every project.
    package var hasProjectTools: Bool
    /// The projects on Drakkar's list, which its tools name; `nil` leaves their line out.
    package var projects: [ListedProject]?
    /// Every connection of the machine, which the agent calls.
    package var connections: [ConnectionCatalog.Entry]

    package init(
        machine: AutomationToolMachine,
        hasAutomationTools: Bool,
        hasConnectionTools: Bool,
        hasProjectTools: Bool,
        projects: [ListedProject]?,
        connections: [ConnectionCatalog.Entry]
    ) {
        self.machine = machine
        self.hasAutomationTools = hasAutomationTools
        self.hasConnectionTools = hasConnectionTools
        self.hasProjectTools = hasProjectTools
        self.projects = projects
        self.connections = connections
    }

    /// The instructions, a line each.
    package var text: String {
        var reached: [String] = []
        if hasAutomationTools { reached.append("all the automations of \(machine.name)") }
        if hasConnectionTools {
            reached.append(reached.isEmpty ? "the connections of \(machine.name)" : "its connections")
        }
        if hasProjectTools { reached.append("the flows and the backlog of any project") }
        var place =
            "You are running inside Drakkar, in Scratch: away from any project, so there is no \"this project\" here "
            + "and Drakkar has no workspaces for you."
        if !reached.isEmpty { place += " Drakkar's tools reach \(reached.joined(separator: ", "))." }
        if let projects { place += " " + ListedProjects.line(of: projects) }
        var lines = [place]
        if hasAutomationTools { lines.append(WorkspaceToolInstructions.automationGuideLine) }
        return (lines + ConnectionCatalog.lines(of: connections, of: .scratch)).joined(separator: "\n")
    }
}
