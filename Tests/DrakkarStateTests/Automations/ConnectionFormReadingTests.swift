import DrakkarCore
import DrakkarModel
import Testing

@testable import DrakkarState

@MainActor
@Suite("What Add connection reads from what is typed")
struct ConnectionFormReadingTests {
    private static func naming(_ names: [String]) -> ConnectionNaming {
        ConnectionNaming(connections: names.map { Connection(name: $0, kind: .secret) })
    }

    @Test("Add connection reads the JSON: reason, taken name, servers and their secrets")
    func reading() {
        #expect(ConnectionForm.read("  ", naming: ConnectionNaming()) == .empty)
        guard case .problem(let bad) = ConnectionForm.read("{", naming: ConnectionNaming()) else {
            Issue.record("no reason")
            return
        }
        #expect(bad.message.hasPrefix("Not valid JSON"))
        let text = #"{"mcpServers": {"chats": {"url": "https://c/mcp", "headers": {"A": "${K}"}}}}"#
        guard case .servers(let servers, let secrets) = ConnectionForm.read(text, naming: ConnectionNaming()) else {
            Issue.record("no servers")
            return
        }
        #expect(servers.map(\.name) == ["chats"])
        #expect(secrets == ["K"])
        guard case .problem(let taken) = ConnectionForm.read(text, naming: Self.naming(["chats"])) else {
            Issue.record("the taken name passed")
            return
        }
        #expect(taken.message == "Couldn’t add: there is already a connection named chats")
    }

    @Test("A plain secret's name must be an env name")
    func secretName() {
        #expect(ConnectionForm.secretNameProblem("TOKEN", naming: ConnectionNaming()) == nil)
        #expect(
            ConnectionForm.secretNameProblem("two words", naming: ConnectionNaming())?.fix
                == "Use letters, digits and _."
        )
        #expect(ConnectionForm.secretNameProblem("TOKEN", naming: Self.naming(["TOKEN"])) != nil)
    }

    @Test("A new connection outside folders takes no folder's name, nor Drakkar's, nor one agents or scripts mix up")
    func newNameInScope() {
        let naming = ConnectionNaming(
            connections: [
                Connection(name: "primrose.landing", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored))),
                Connection(name: "primrose.API_KEY", kind: .secret),
            ],
            folders: ["primrose"]
        )
        #expect(ConnectionForm.serverNameProblem("landing", naming: naming) == nil)
        #expect(
            ConnectionForm.serverNameProblem("primrose", naming: naming)?.message
                == "Couldn’t add: there is already a folder named primrose"
        )
        #expect(
            ConnectionForm.serverNameProblem("drakkar", naming: naming)?.message
                == "Couldn’t add: drakkar is Drakkar’s own name"
        )
        #expect(
            naming.problem("primrose_landing", kind: .mcpHTTP(MCPHTTPServer(url: "https://x")))
                == .sameForAgents(other: "primrose.landing", as: "primrose_landing")
        )
        #expect(
            // A secret of one name in a folder and outside it may be: an agent that gets both gets neither.
            ConnectionForm.secretNameProblem("API_KEY", naming: naming) == nil
        )
    }

    @Test("A new connection's name in a folder is checked against that folder's names only")
    func namingInFolder() {
        let secret = Connection(name: "prod.TOKEN", kind: .secret)
        let inProd = ConnectionNaming(connections: [secret], folders: ["prod"], folder: "prod")
        #expect(inProd.problem("TOKEN", kind: .secret) != nil)
        #expect(inProd.problem("OTHER", kind: .secret) == nil)
        let outside = ConnectionNaming(connections: [secret], folders: ["prod"])
        #expect(outside.problem("TOKEN", kind: .secret) == nil)
    }

    @Test("A host's address shows its port unless it is 22, or always when asked")
    func address() {
        let plain = SSHServer(host: "example.com", user: "deploy", key: .stored)
        #expect(plain.address() == "deploy@example.com")
        #expect(plain.address(withPort: true) == "deploy@example.com:22")
        let other = SSHServer(host: "example.com", port: 2222, user: "deploy", key: .stored)
        #expect(other.address() == "deploy@example.com:2222")
    }
}
