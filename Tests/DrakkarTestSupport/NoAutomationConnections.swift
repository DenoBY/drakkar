import DrakkarModel
import Foundation

/// Connections for automations that never run: none stands, none is reached.
package struct NoAutomationConnections: AutomationConnectionSource {
    package init() {}

    package func stands(_ automation: Automation) async -> Bool { false }
    package func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {}
    package func tools(of automation: Automation) async -> [AgentHeadlessTool] { AutomationInboxTools.always }
    package func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal)
        -> [AgentMCPServer]
    {
        []
    }
    package func turnedOff(for automation: Automation) async -> [String] {
        []
    }

    package func scriptSecrets(of automation: Automation) async throws(AutomationConnectionRefusal)
        -> AutomationScriptSecrets?
    {
        nil
    }
    package func sshNames(of automation: Automation) async -> [String] { [] }
    package func writeSSHCommand(for names: [String], in folder: URL) throws {}
    package func removeLeftovers(olderThan moment: Date) {}
}
