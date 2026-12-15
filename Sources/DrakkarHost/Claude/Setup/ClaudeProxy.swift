import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The proxy the client gave a server's agents, kept in the host's secrets with its password, 0600.
///
/// The agents read it at each start through their settings file, the downloads of Claude Code and the sign-in through
/// their environment; without one they go by the host's own environment.
package struct ClaudeProxy: Sendable {
    let folders: ClaudeSetupFolders

    package init(folders: ClaudeSetupFolders) {
        self.folders = folders
    }

    /// The proxy kept, `nil` when the client gave none.
    package func kept() -> AgentProxy? {
        stored.read().content
    }

    private var stored: VersionedFile<AgentProxy> {
        folders.stored(folders.proxy, versions: Versions.self)
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// Keeps `proxy` for the agents' next starts; `nil` forgets the one kept.
    ///
    /// - Throws: `ClaudeSetupFailure.diskFailed` when it can't be written or removed.
    package func keep(_ proxy: AgentProxy?) throws(ClaudeSetupFailure) {
        do throws(VersionedFileError) {
            if let proxy {
                try stored.write(proxy)
            } else {
                try stored.remove()
            }
        } catch {
            throw .diskFailed(error.sentence)
        }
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
            arguments: AgentProxyProbe.claude.arguments,
            environment: environment
        )
        request.inheritsEnvironment = false
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch ProcessError.executableNotFound {
            return AgentProxyProbe.claude.result(status: 127, output: "", errorOutput: "", proxy: proxy)
        } catch {
            return .failed(ErrorText.of(error))
        }
        return AgentProxyProbe.claude.result(
            status: result.status,
            output: result.stdoutText,
            errorOutput: result.stderrText,
            proxy: proxy ?? ClaudeSettingsProxy.proxy(fromEnvironment: variables)
        )
    }
}
