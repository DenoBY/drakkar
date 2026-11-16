import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The connections a machine that syncs them gets are this Mac's files as they are: the definitions go out as the
/// files write them, and reading them for a sync leaves the files byte for byte.
struct ConnectionSyncSamplesTests {
    /// Every kind of connection, as this Mac's files hold them.
    private static let sample = """
        {
          "connections" : [
            {
              "kind" : "mcp",
              "name" : "logs",
              "server" : {
                "args" : [
                  "serve"
                ],
                "command" : "logs-server",
                "env" : {
                  "LOGS_TOKEN" : "${LOGS_TOKEN}"
                }
              }
            },
            {
              "kind" : "mcp",
              "name" : "tracker",
              "server" : {
                "headers" : {
                  "Authorization" : "Bearer ${API_KEY}"
                },
                "url" : "https://mcp.example.com/sse"
              }
            },
            {
              "host" : "db.example.com",
              "kind" : "ssh",
              "name" : "db",
              "port" : 2222,
              "user" : "deploy"
            },
            {
              "host" : "files.example.com",
              "key_file" : "~/.ssh/id_ed25519",
              "kind" : "ssh",
              "name" : "files",
              "port" : 22,
              "user" : "me"
            },
            {
              "kind" : "secret",
              "name" : "stripe"
            }
          ],
          "version" : 2
        }
        """

    @Test func definitionsGoOutAsTheFilesWriteThemAndTheFilesStayAsTheyAre() async throws {
        let temp = try TempFolder()
        let live = temp.url.appending(path: ConnectionsConfig.fileName)
        let allowed = temp.url.appending(path: ConnectionsConfig.allowedFileName)
        try Data(Self.sample.utf8).write(to: live)
        try Data(Self.sample.utf8).write(to: allowed)
        let config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain(items: [:]))

        let entries = await config.snapshot().entries
        let objects = try JSONDecoder().decode(JSONValue.self, from: Data(Self.sample.utf8))["connections"]?.arrayValue
        let byName = Dictionary(
            uniqueKeysWithValues: (objects ?? []).compactMap { object in
                object["name"]?.stringValue.map { ($0, object) }
            }
        )
        #expect(entries.count == 5)
        for entry in entries {
            let connection = try #require(entry.allowed)
            let synced = try connection.synced(binding: .none)
            #expect(synced.name == entry.name)
            #expect(synced.definition == byName[entry.name])
            #expect(try Connection(synced: synced) == connection)
        }
        #expect(try Data(contentsOf: live) == Data(Self.sample.utf8))
        #expect(try Data(contentsOf: allowed) == Data(Self.sample.utf8))
    }

    @Test func aMachineKeepsTheBindingItIsGivenAndADefinitionReadsBack() throws {
        let connection = Connection(name: "primrose.landing", kind: .mcpHTTP(MCPHTTPServer(url: "https://x.example")))
        let synced = try connection.synced(binding: ConnectionBinding(projects: ["/srv/primrose"], scratch: true))
        #expect(synced.binding == ConnectionBinding(projects: ["/srv/primrose"], scratch: true))
        let sent = try JSONDecoder().decode(SyncedConnection.self, from: JSONEncoder().encode(synced))
        #expect(try Connection(synced: sent) == connection)
    }

    @Test func eachServersKeyPathLivesInTheFileAndAnAgentsVersionKeepsThem() throws {
        let sample = """
            {"host":"logs.example.com","kind":"ssh","machine_keys":{"6f1c":"~/.ssh/prod_ed25519"},\
            "name":"prod-logs","port":22,"user":"deploy"}
            """
        let connection = try JSONDecoder().decode(Connection.self, from: Data(sample.utf8))
        guard case .ssh(let server) = connection.kind else {
            Issue.record("\(connection)")
            return
        }
        #expect(server.machineKeys == ["6f1c": "~/.ssh/prod_ed25519"])
        #expect(try JSONDecoder().decode(Connection.self, from: JSONEncoder().encode(connection)) == connection)
        // A path that would be an option of ssh is refused.
        let bad = sample.replacing("~/.ssh/prod_ed25519", with: "-oProxyCommand=x")
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Connection.self, from: Data(bad.utf8)) }
        // A relative path would be read from another folder by each of its users.
        #expect(!SSHServer.isKeyPath("keys/prod") && SSHServer.isKeyPath("/srv/keys/prod"))
    }
}
