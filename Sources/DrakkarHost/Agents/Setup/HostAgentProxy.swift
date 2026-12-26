import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The proxy of a server: one for every agent the host sets up, their downloads and their sign-ins.
///
/// The client gives it and the host keeps it in its secrets with its password, 0600; without one they go by the host's
/// own environment. The file is named after the first agent a host ever set up: under another name a server would lose
/// its proxy with an update.
package struct HostAgentProxy: Sendable {
    static let fileName = "claude-proxy.json"
    /// The proxy variables taken from the host's own environment when the client gave no proxy.
    static let variables = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "NO_PROXY", "no_proxy"]

    private let secrets: URL
    private let hostEnvironment: [String: String]

    /// - Parameters:
    ///   - secrets: The host's folder of secrets.
    ///   - hostEnvironment: The host's own environment.
    package init(secrets: URL, hostEnvironment: [String: String]) {
        self.secrets = secrets
        self.hostEnvironment = hostEnvironment
    }

    /// The proxy kept, `nil` when the client gave none.
    package func kept() -> AgentProxy? {
        stored.read().content
    }

    var stored: VersionedFile<AgentProxy> {
        VersionedFile(
            url: secrets.appending(path: Self.fileName, directoryHint: .notDirectory),
            versions: Versions.self,
            stamp: .implied,
            mode: 0o600
        )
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
    /// - Throws: `AgentSetupFailure.diskFailed` when it can't be written or removed.
    package func keep(_ proxy: AgentProxy?) throws(AgentSetupFailure) {
        do throws(VersionedFileError) {
            if let proxy {
                try stored.write(proxy)
            } else {
                try stored.remove()
            }
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
    }

    /// The variables Drakkar's own programs reach the network by, downloads and sign-ins among them: those of the
    /// proxy the client gave, else the host's own.
    package func ofPrograms() -> [String: String] {
        given() ?? ofHost
    }

    /// The variables of the agents' environment: none when the client gave a proxy, which the files the agents start
    /// with carry (``ofAgentFiles()``), else the host's own.
    func ofAgents() -> [String: String] {
        given() == nil ? ofHost : [:]
    }

    /// The variables the agents' files carry over the project's and the user's: the proxy the client gave, else the
    /// host's own `NO_PROXY` with loopback.
    ///
    /// Settings of the command line win over a project's own, whose `env` would beat an environment; `NO_PROXY` there
    /// keeps the hooks on loopback, also from a proxy such a file sets.
    func ofAgentFiles() -> [String: String] {
        given() ?? NoProxy.keepingLoopback(settings: [:], environment: hostEnvironment)
    }

    private func given() -> [String: String]? {
        guard let variables = kept()?.variables, !variables.isEmpty else { return nil }
        return variables
    }

    private var ofHost: [String: String] {
        hostEnvironment.filter { Self.variables.contains($0.key) }
    }

    /// Asks the host an agent talks to through the proxy the agents get, as they would.
    func check(_ probe: AgentProxyProbe, by runner: any ProcessRunner) async -> AgentProxyCheck {
        let proxy = kept()
        let variables = ofPrograms()
        var request = ProcessRequest(
            executable: "curl",
            arguments: probe.arguments,
            environment: variables.merging(["PATH": HostAgentEnvironment.systemPath]) { $1 }
        )
        request.inheritsEnvironment = false
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch ProcessError.executableNotFound {
            return probe.result(status: 127, output: "", errorOutput: "", proxy: proxy)
        } catch {
            return .failed(ErrorText.of(error))
        }
        return probe.result(
            status: result.status,
            output: result.stdoutText,
            errorOutput: result.stderrText,
            proxy: proxy ?? AgentProxy.inEnvironment(variables)
        )
    }
}
