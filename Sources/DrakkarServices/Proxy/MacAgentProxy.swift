import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization

/// This Mac's proxy for its agents outside the window: the passwords' Keychain accounts, the proxy a process that
/// is not the app reads from Drakkar's settings and Keychain, and the check through `curl`.
package enum MacAgentProxy {
    /// The Keychain account of This Mac's Custom password.
    package static let macAccount = "mac"

    /// The Keychain account of a server's Custom password, by its setting's key.
    package static func serverAccount(_ key: String) -> String {
        "server.\(key)"
    }

    /// The proxy variables This Mac's agents start with, as a process apart from the app reads them, such as the
    /// background program of automations: empty while This Mac is on None.
    ///
    /// - Parameters:
    ///   - settings: Drakkar's settings.
    ///   - keychain: The proxies' passwords; a password it can't give leaves the proxy without one.
    /// - Returns: ``AgentProxy/variables``, or none.
    package static func variables(settings: Settings, keychain: any KeychainStore) async -> [String: String] {
        guard let setting = settings.agentProxy, setting.mode == .custom else { return [:] }
        var password = ""
        if !setting.fields.user.isEmpty {
            password = (try? await keychain.value(of: macAccount)) ?? ""
        }
        let proxy = AgentProxyResolution.mac(mode: setting.mode, custom: setting.fields.proxy(password: password))
        return proxy?.variables ?? [:]
    }

    /// Asks the Anthropic API from This Mac through `proxy`, as its agents would.
    ///
    /// - Parameters:
    ///   - proxy: The proxy; `nil` checks the way without one.
    ///   - runner: Runs `curl`.
    /// - Returns: The result.
    package static func check(_ proxy: AgentProxy?, runner: any ProcessRunner) async -> AgentProxyCheck {
        var request = ProcessRequest(
            executable: "/usr/bin/curl",
            arguments: AgentProxyProbe.arguments,
            environment: AgentProxyProbe.environment(proxy: proxy, path: "/usr/bin:/bin:/usr/sbin:/sbin")
        )
        request.inheritsEnvironment = false
        do {
            let result = try await runner.run(request)
            return AgentProxyProbe.result(
                status: result.status,
                output: result.stdoutText,
                errorOutput: result.stderrText,
                proxy: proxy
            )
        } catch ProcessError.executableNotFound {
            return AgentProxyProbe.result(status: 127, output: "", errorOutput: "", proxy: proxy)
        } catch {
            return .failed("\(error)")
        }
    }
}

/// The proxy variables This Mac's agents start with, which the window sets and its launchers and agent files read:
/// empty while Drakkar sets none.
package final class AgentProxyVariables: Sendable {
    private let current = Mutex<[String: String]>([:])

    package init() {}

    /// The variables now.
    package var value: [String: String] {
        current.withLock { $0 }
    }

    /// Makes `variables` the ones new agents start with.
    ///
    /// - Returns: Whether they differ from those before.
    @discardableResult
    package func set(_ variables: [String: String]) -> Bool {
        current.withLock { value in
            defer { value = variables }
            return value != variables
        }
    }
}
