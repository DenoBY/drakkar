#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an automation's agent gets of its connections: nothing of theirs in its config, only Drakkar's own server, which
/// lists and calls the tools the automation turned on (``ConnectionGateway``), and the plain secrets turned on in its
/// environment.
package enum AutomationConnectionTools {
    /// The tools of Drakkar's own server that reach the connections.
    package static let calls: [AgentHeadlessTool] = [
        .mcp(server: AutomationInboxTools.serverName, tool: AutomationMCPTools.connectionList),
        .mcp(server: AutomationInboxTools.serverName, tool: AutomationMCPTools.connectionCall),
    ]

    /// The tools the agent of a run has: Drakkar's own, the agent's own the automation turned on, and the two that reach
    /// its connections when it turned on a tool of one.
    ///
    /// - Parameters:
    ///   - automation: The automation.
    ///   - folders: The folders of the connections, which a server's full name may start with.
    /// - Returns: The tools.
    package static func agentTools(of automation: Automation, folders: Set<String>) -> [AgentHeadlessTool] {
        let own = automation.tools.compactMap { AgentHeadlessTool(name: $0, folders: folders) }.filter { tool in
            guard case .mcp(let server, _) = tool else { return true }
            return server == AutomationInboxTools.serverName
        }
        let reaches = !automation.connectionServers(folders: folders).isEmpty
        return AutomationInboxTools.always + own + (reaches ? calls : [])
    }
}

extension Automation {
    /// The connections it turned on a tool of, each once in their order, Drakkar's own server left out.
    package func connectionServers(folders: Set<String>) -> [String] {
        var names: [String] = []
        for tool in tools {
            guard case .server(let name, _)? = AutomationToolName(tool, folders: folders),
                name != AutomationInboxTools.serverName, !names.contains(name)
            else { continue }
            names.append(name)
        }
        return names
    }

    /// The plain secrets it turned on, `secret(<connection>)`, each once in their order.
    package var turnedOnSecrets: [String] {
        var names: [String] = []
        for tool in tools {
            guard case .secret(let name)? = AutomationToolName(tool), !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    /// Every connection it takes, servers then secrets, each once.
    package func connectionNames(folders: Set<String>) -> [String] {
        let servers = connectionServers(folders: folders)
        return servers + turnedOnSecrets.filter { !servers.contains($0) }
    }

    /// The set of tools a gateway checks a call of its run against.
    package var toolSet: Set<String> {
        Set(tools)
    }

    /// Whether its scripts' `ssh` reaches the SSH connection `name`: it turned on the connection's `exec`, or named
    /// the connection in an old `secret_from`; its file tools alone run no command.
    package func scriptsRunCommands(on name: String) -> Bool {
        ConnectionCallTool.isOn(name, SSHExecTool.toolName, in: toolSet) || turnedOnSecrets.contains(name)
    }
}

/// How long the agent of a run lets a call to a connection take.
package enum AutomationConnectionLimits {
    /// The agent of a run drops a tool call silent for 30 minutes (`MCPConfig.toolIdleLimit`): a call ends a minute
    /// before, so the agent hears why.
    package static let callLimit = SSHExecTool.maxCommandLimit(agentIdleLimit: .seconds(1800))
}

/// What the agent of a run is told of its connections, in the instructions of Drakkar's own server.
package enum AutomationConnectionWords {
    /// How to reach what it turned on.
    package static func instructions(servers: [String], secrets: [String]) -> String? {
        var lines: [String] = []
        if !servers.isEmpty {
            lines.append(
                "Call the tools of \(servers.joined(separator: ", ")) with \(AutomationMCPTools.connectionCall); "
                    + "\(AutomationMCPTools.connectionList) shows each tool and its arguments. Drakkar makes the call "
                    + "with their keys, which you never see."
            )
        }
        if !secrets.isEmpty {
            let variables = secrets.map { "$" + ConnectionEnv.variable(of: $0) }.joined(separator: ", ")
            lines.append("These secrets are in your environment: \(variables).")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}
