import DrakkarCore
import DrakkarModel
import Foundation

/// What a config will run and where its secrets go: what the yellow block lists before Allow.
///
/// It shows the settings as they are in the file, with `${NAME}` and never a value from Keychain.
package struct ConnectionRunSummary: Sendable, Hashable {
    /// What starts or is contacted.
    package enum Target: Sendable, Hashable {
        case command(program: String, arguments: [String])
        case url(String)
        case ssh(host: String, port: Int, user: String)
        /// A plain secret starts nothing.
        case nothing
    }

    /// Where one secret's value ends up.
    package enum Destination: Sendable, Hashable, CustomStringConvertible {
        case command
        /// By position from 1.
        case argument(Int)
        case environment(String)
        case url
        case header(String)
        case sshKey
        /// A plain secret, given only to the scripts that name it.
        case scripts

        package var description: String {
            switch self {
            case .command: "the command"
            case .argument(let position): "argument \(position)"
            case .environment(let name): "env \(name)"
            case .url: "the URL"
            case .header(let name): "header \(name)"
            case .sshKey: "the SSH key"
            case .scripts: "scripts that name it"
            }
        }
    }

    /// One secret going to one place.
    package struct SecretRoute: Sendable, Hashable {
        package var secret: String
        package var destination: Destination
    }

    package var target: Target
    /// Every place a secret goes, in the order of the settings.
    package var secrets: [SecretRoute]
}

extension ConnectionRunSummary: CustomStringConvertible, CustomReflectable {
    package var description: String { "what a connection runs" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

extension Connection {
    /// What this config runs and where its secrets go.
    package var runSummary: ConnectionRunSummary {
        typealias Route = ConnectionRunSummary.SecretRoute
        func routes(_ text: String, to destination: ConnectionRunSummary.Destination) -> [Route] {
            SecretReference.names(in: text).map { Route(secret: $0, destination: destination) }
        }
        switch kind {
        case .mcpStdio(let server):
            let arguments = server.args.enumerated().flatMap { routes($1, to: .argument($0 + 1)) }
            let environment = server.env.keys.sorted().flatMap { routes(server.env[$0] ?? "", to: .environment($0)) }
            return ConnectionRunSummary(
                target: .command(program: server.command, arguments: server.args),
                secrets: routes(server.command, to: .command) + arguments + environment
            )
        case .mcpHTTP(let server):
            let headers = server.headers.keys.sorted().flatMap { routes(server.headers[$0] ?? "", to: .header($0)) }
            return ConnectionRunSummary(target: .url(server.url), secrets: routes(server.url, to: .url) + headers)
        case .ssh(let server):
            return ConnectionRunSummary(
                target: .ssh(host: server.host, port: server.port, user: server.user),
                secrets: keychainSecretNames.map { Route(secret: $0, destination: .sshKey) }
            )
        case .secret:
            return ConnectionRunSummary(target: .nothing, secrets: [Route(secret: name, destination: .scripts)])
        }
    }
}
