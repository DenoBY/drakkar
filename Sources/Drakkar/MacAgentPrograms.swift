import DrakkarMachineLink
import DrakkarModel
import DrakkarServices

struct MacAgentPrograms: Sendable {
    let parts: [AgentKind: ServerAgentParts]
    let settings: @Sendable (AgentKind) async -> (path: String?, proxy: AgentProxy?)

    /// Those installed, looked for at once: each asks its program for the version.
    func found() async -> [AgentKind: MacAgentProgram] {
        await withTaskGroup(of: (AgentKind, MacAgentProgram?).self) { group in
            for (agent, parts) in parts {
                group.addTask {
                    let (path, proxy) = await settings(agent)
                    return (agent, await parts.program(path, proxy))
                }
            }
            var found: [AgentKind: MacAgentProgram] = [:]
            for await (agent, program) in group { found[agent] = program }
            return found
        }
    }

    func forServers() async -> [AgentKind: MacAgent] {
        var agents: [AgentKind: MacAgent] = [:]
        for (agent, program) in await found() {
            guard let parts = parts[agent] else { continue }
            agents[agent] = MacAgent(
                version: program.version,
                instructions: parts.instructions,
                settings: parts.settings
            )
        }
        return agents
    }
}
