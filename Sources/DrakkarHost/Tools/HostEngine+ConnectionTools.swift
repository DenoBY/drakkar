import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// The connections of a server's agents: `connection_list` and `connection_call` through the server's gateway, and the
// plain secrets in their environment: those bound to their project, every one for Scratch. The agent of Scratch, which
// has no project, gets these two tools alone and reaches every connection this server keeps.
extension HostEngine {
    /// The tools the agent of Scratch gets from the engine.
    static let scratchToolNames: Set<String> = [AutomationMCPTools.connectionList, AutomationMCPTools.connectionCall]

    /// The server's gateway, made at the first call; `nil` on a host without the Mac's connections.
    func connectionGateway() -> ServerConnectionGateway? {
        if let held = heldConnectionGateway { return held }
        guard let connectionStore else { return nil }
        let gateway = ServerConnectionGateway(
            connections: ServerAutomationConnections(
                store: connectionStore,
                program: "",
                log: platform.log,
                sessions: adapters.agents.sessionVariables
            ),
            processes: platform.processes,
            environment: ProcessInfo.processInfo.environment,
            folder: FileManager.default.temporaryDirectory,
            home: SSHKeyPath.home,
            journal: connectionCalls,
            log: platform.log.in(.automations)
        )
        heldConnectionGateway = gateway
        return gateway
    }

    /// Stops the servers the gateway keeps, as the daemon ends.
    package func stopConnections() async {
        await heldConnectionGateway?.stopAll()
    }

    /// The plain secrets the agents of `target` start with, by variable.
    func connectionEnvironment(for target: ConnectionTarget) async -> [String: String] {
        guard let connectionStore else { return [:] }
        let connections = ServerAutomationConnections(
            store: connectionStore,
            program: "",
            log: platform.log,
            sessions: adapters.agents.sessionVariables
        )
        return await connections.agentEnvironment(for: target)
    }

    /// The connections of the Mac's this server keeps that the agents of `target` have, for their instructions: names
    /// and kinds only.
    func connectionCatalog(for target: ConnectionTarget) async -> [ConnectionCatalog.Entry] {
        guard let connectionStore, let kept = try? await connectionStore.list() else { return [] }
        return kept.filter { $0.binding.includes(target, by: SyncedConnection.rootKey) }
            .compactMap(ConnectionCatalog.entry(of:))
            .filter { ConnectionCatalog.isHeld($0, by: target) }
    }

    /// The definitions of the tools of the agent of Scratch.
    func scratchToolDefinitions() -> [MCPTool] {
        guard connectionStore != nil else { return [] }
        let list = AutomationMCPTools.definitions(inScratch: true, on: .server)
            .filter { $0.name == AutomationMCPTools.connectionList }
        return list + [ConnectionCallTool.definition()]
    }

    /// Answers `connection_list` or `connection_call` for the agent of Scratch.
    func answerScratchTool(_ params: AgentToolParams) async -> AgentToolAnswer {
        let folder = adapters.defaultAgent.setup?.scratch.path(percentEncoded: false)
        return await answerConnectionTool(params, as: .scratch, folder: folder)
    }

    /// Answers `connection_list` or `connection_call` for an agent of `target`.
    ///
    /// - Parameters:
    ///   - params: The call.
    ///   - target: Its project, by root here, or Scratch.
    ///   - folder: The folder of its task, where an SSH connection's file tools copy to and from; `nil` for none.
    /// - Returns: The answer.
    func answerConnectionTool(
        _ params: AgentToolParams,
        as target: ConnectionTarget,
        folder: String?
    ) async -> AgentToolAnswer {
        guard let gateway = connectionGateway() else {
            return AgentToolAnswer(text: "This server keeps no connections of the Mac.", isError: true)
        }
        if params.tool == AutomationMCPTools.connectionCall {
            switch ConnectionCallTool.request(from: params.arguments) {
            case .failure(let refusal):
                return AgentToolAnswer(text: refusal.description, isError: true)
            case .success(let request):
                let result = await gateway.call(
                    request.connection,
                    tool: request.tool,
                    arguments: request.arguments,
                    for: .agent(target, folder: folder)
                )
                // The clients hear of it now, not after the journal's watch: a machine may have none.
                tellConnectionCalls()
                return AgentToolAnswer(text: result.text, isError: result.isError)
            }
        }
        do throws(AutomationToolRefusal) {
            let listed = try await listConnections(for: target, gateway: gateway)
            return AgentToolAnswer(text: BacklogToolAnswers.text(of: listed), isError: false)
        } catch {
            return AgentToolAnswer(text: error.message, isError: true)
        }
    }

    /// The connections of the Mac's this server keeps that the agent looks after: for an agent of a project those bound
    /// to its project, for Scratch every one; settings can hold what was pasted, so only what names no value.
    private func listConnections(
        for target: ConnectionTarget,
        gateway: ServerConnectionGateway
    ) async throws(AutomationToolRefusal) -> JSONValue {
        let kept: [SyncedConnection]
        do throws(HostError) {
            kept = try await connectionStore?.list() ?? []
        } catch {
            throw AutomationToolRefusal("Drakkar could not read this server's connections.")
        }
        let shown = kept.filter { $0.binding.includes(target, by: SyncedConnection.rootKey) }
        var items: [JSONValue] = []
        for connection in shown {
            var object: [String: JSONValue] = ["connection": .string(connection.name)]
            let definition = connection.definition
            if let kind = definition["kind"]?.stringValue { object["kind"] = .string(kind) }
            for key in ["host", "user", "port"] {
                if let value = definition[key] { object[key] = value }
            }
            if let command = definition["server"]?["command"] { object["command"] = command }
            if let folder = connection.name.firstIndex(of: ".").map({ String(connection.name[..<$0]) }) {
                object["folder"] = .string(folder)
            }
            if definition["kind"]?.stringValue == "secret" {
                object["env"] = .string(ConnectionEnv.variable(of: connection.name))
            } else {
                do throws(ConnectionCallRefusal) {
                    object["tools"] = ConnectionCallTool.json(of: try await gateway.listedTools(of: connection.name))
                } catch {
                    object["tools_problem"] = .string(error.description)
                }
            }
            items.append(.object(object))
        }
        return ["connections": .array(items)]
    }
}
