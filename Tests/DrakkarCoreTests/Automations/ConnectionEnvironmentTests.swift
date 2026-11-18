import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@Suite("The environment of a connection's server")
struct ConnectionEnvironmentTests {
    private static let server = SSHServer(host: "198.51.100.2", user: "deploy", key: .file("~/.ssh/id_ed25519"))

    private func roundTrip(_ connection: Connection) throws -> Connection {
        try JSONDecoder().decode(Connection.self, from: try JSONEncoder().encode(connection))
    }

    @Test("An SSH host or an MCP server keeps its environment through the file")
    func roundTrip() throws {
        let ssh = Connection(name: "prod-server1", kind: .ssh(Self.server), environment: .production)
        #expect(try roundTrip(ssh) == ssh)
        let mcp = Connection(
            name: "tracker",
            kind: .mcpHTTP(MCPHTTPServer(url: "https://tracker.example/mcp")),
            environment: .staging
        )
        #expect(try roundTrip(mcp) == mcp)
        let written = try #require(String(bytes: try JSONEncoder().encode(ssh), encoding: .utf8))
        #expect(written.contains("\"environment\":\"production\""))
    }

    @Test("A file from before, or of an environment this Drakkar does not know, reads as none")
    func oldFiles() throws {
        let before = #"{"name":"prod","kind":"ssh","host":"10.0.0.1","port":22,"user":"deploy"}"#
        #expect(try JSONDecoder().decode(Connection.self, from: Data(before.utf8)).environment == nil)
        let unknown = #"{"name":"prod","kind":"ssh","host":"10.0.0.1","user":"deploy","environment":"qa"}"#
        #expect(try JSONDecoder().decode(Connection.self, from: Data(unknown.utf8)).environment == nil)
        let none = Connection(name: "landing", kind: .ssh(Self.server))
        let written = try #require(String(bytes: try JSONEncoder().encode(none), encoding: .utf8))
        #expect(!written.contains("environment"))
    }

    @Test("A plain secret is no server: it never has an environment")
    func secrets() throws {
        var secret = Connection(name: "TOKEN", kind: .secret, environment: .production)
        #expect(secret.environment == nil)
        secret.environment = .staging
        #expect(secret.environment == nil)
        let forced = #"{"name":"TOKEN","kind":"secret","environment":"production"}"#
        #expect(try JSONDecoder().decode(Connection.self, from: Data(forced.utf8)).environment == nil)
    }

    @Test("A server that syncs connections gets the environment, and its agents' catalog says it")
    func synced() throws {
        let ssh = Connection(name: "prod-server1", kind: .ssh(Self.server), environment: .production)
        let kept = try ssh.synced(binding: ConnectionBinding(projects: ["/srv/shop"]))
        #expect(try Connection(synced: kept) == ssh)
        let entry = try #require(ConnectionCatalog.entry(of: kept))
        #expect(entry == ConnectionCatalog.Entry(name: "prod-server1", kind: .ssh, environment: .production))
    }
}
