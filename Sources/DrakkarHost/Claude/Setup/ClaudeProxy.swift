import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The proxy the client gave a server's agents, kept in the host's secrets with its password, 0600.
///
/// The agents and the downloads of Claude Code read it at each start; without one they go by the host's own
/// environment. Proxy variables an older Drakkar carried into the agents' `settings.json` go when a proxy is given:
/// Claude Code puts its settings' `env` over its environment, and they would win over the one given.
package struct ClaudeProxy: Sendable {
    let folders: ClaudeSetupFolders

    package init(folders: ClaudeSetupFolders) {
        self.folders = folders
    }

    /// The proxy kept, `nil` when the client gave none.
    package func kept() -> AgentProxy? {
        guard let data = try? StoredFile.read(folders.proxy) else { return nil }
        return try? JSONDecoder().decode(AgentProxy.self, from: data)
    }

    /// Keeps `proxy` for the agents' next starts; `nil` forgets the one kept.
    ///
    /// - Throws: `ClaudeSetupFailure.diskFailed` when it can't be written or removed.
    package func keep(_ proxy: AgentProxy?) throws(ClaudeSetupFailure) {
        do {
            if let proxy {
                try StoredFile.write(try StoredFile.encode(proxy), to: folders.proxy)
            } else {
                try StoredFile.remove(folders.proxy)
            }
        } catch {
            throw .diskFailed("\(error)")
        }
        dropCarriedProxy()
    }

    /// Removes the proxy variables from `env` of the agents' `settings.json`.
    private func dropCarriedProxy() {
        guard let data = try? StoredFile.read(folders.settings),
            case .object(var settings) = try? JSONDecoder().decode(JSONValue.self, from: data),
            case .object(var env) = settings["env"],
            env.keys.contains(where: ClaudeSettingsTransfer.proxyVariables.contains)
        else { return }
        env = env.filter { !ClaudeSettingsTransfer.proxyVariables.contains($0.key) }
        settings["env"] = .object(env)
        _ = try? StoredFile.write(try StoredFile.encode(JSONValue.object(settings)), to: folders.settings)
    }

    /// Asks the Anthropic API through the proxy of `variables`, as the agents would.
    ///
    /// - Parameters:
    ///   - proxy: The proxy the agents get, `nil` for none.
    ///   - variables: The proxy variables the agents get: `proxy`'s, or the host's own.
    ///   - runner: Runs `curl`.
    /// - Returns: The result.
    static func check(
        _ proxy: AgentProxy?,
        variables: [String: String],
        runner: any ProcessRunner
    ) async -> AgentProxyCheck {
        var environment = variables
        environment["PATH"] = HostClaudeEnvironment.systemPath
        var request = ProcessRequest(
            executable: "curl",
            arguments: AgentProxyProbe.arguments,
            environment: environment
        )
        request.inheritsEnvironment = false
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch ProcessError.executableNotFound {
            return AgentProxyProbe.result(status: 127, output: "", errorOutput: "", proxy: proxy)
        } catch {
            return .failed("\(error)")
        }
        return AgentProxyProbe.result(
            status: result.status,
            output: result.stdoutText,
            errorOutput: result.stderrText,
            proxy: proxy ?? ClaudeSettingsProxy.proxy(fromEnvironment: variables)
        )
    }
}
