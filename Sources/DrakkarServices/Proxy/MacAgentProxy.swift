import DrakkarCore
import DrakkarModel
import Foundation

/// This Mac's proxy for its agents outside the window: the passwords' Keychain accounts, the proxy a process that
/// is not the app reads from Drakkar's settings and Keychain, and the check through `curl`.
package enum MacAgentProxy {
    /// The Keychain account of This Mac's Custom password.
    package static let macAccount = "mac"

    private static let log = DrakkarLog(.machines)

    /// The Keychain account of a server's Custom password, by its setting's key.
    package static func serverAccount(_ key: String) -> String {
        "server.\(key)"
    }

    /// The password of `account`: empty when Keychain has none, or does not give it, which is logged.
    ///
    /// - Parameters:
    ///   - account: The account, ``macAccount`` or ``serverAccount(_:)``.
    ///   - keychain: The proxies' passwords.
    /// - Returns: The password.
    package static func password(of account: String, in keychain: any KeychainStore) async -> String {
        do throws(KeychainError) {
            return try await keychain.value(of: account) ?? ""
        } catch {
            log.error("A proxy's password was not read", error: error, context: account)
            return ""
        }
    }

    /// The proxy This Mac's agents start with, as a process apart from the app reads it, such as the background
    /// program of automations: `nil` while This Mac is on None.
    ///
    /// - Parameters:
    ///   - settings: Drakkar's settings.
    ///   - keychain: The proxies' passwords; a password it can't give leaves the proxy without one.
    /// - Returns: The proxy, or none.
    package static func proxy(settings: Settings, keychain: any KeychainStore) async -> AgentProxy? {
        guard let setting = settings.agentProxy, setting.mode == .custom else { return nil }
        let password = setting.fields.user.isEmpty ? "" : await password(of: macAccount, in: keychain)
        return AgentProxyResolution.mac(mode: setting.mode, custom: setting.fields.proxy(password: password))
    }

    package static func check(
        _ proxy: AgentProxy?,
        for agents: [any AgentDefinition],
        runner: any ProcessRunner
    ) async -> AgentProxyCheck {
        var checks: [AgentProxyCheck] = []
        for agent in agents {
            let check = await check(proxy, probe: agent.proxyProbe, runner: runner)
            guard check.isReached else { return check }
            checks.append(check)
        }
        return AgentProxyCheck.summary(checks) ?? .failed("No agent to check for")
    }

    /// Asks the host an agent talks to from This Mac through `proxy`, as the agent would.
    ///
    /// - Parameters:
    ///   - proxy: The proxy; `nil` checks the way without one.
    ///   - probe: The agent's host, as its adapter names it.
    ///   - runner: Runs `curl`.
    /// - Returns: The result.
    package static func check(
        _ proxy: AgentProxy?,
        probe: AgentProxyProbe,
        runner: any ProcessRunner
    ) async -> AgentProxyCheck {
        var request = ProcessRequest(
            executable: "/usr/bin/curl",
            arguments: probe.arguments,
            environment: AgentProxyProbe.environment(proxy: proxy, path: "/usr/bin:/bin:/usr/sbin:/sbin")
        )
        request.inheritsEnvironment = false
        do {
            let result = try await runner.run(request)
            return probe.result(
                status: result.status,
                output: result.stdoutText,
                errorOutput: result.stderrText,
                proxy: proxy
            )
        } catch ProcessError.executableNotFound {
            return probe.result(status: 127, output: "", errorOutput: "", proxy: proxy)
        } catch {
            return .failed(ErrorText.of(error))
        }
    }
}
