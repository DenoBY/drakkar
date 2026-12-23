import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite(.hangGuard)
struct ConnectionImporterTests {
    /// Written only into temporary folders: no test reads the real `~/.claude.json`.
    private static let settings = #"""
        {
          "numStartups": 12,
          "projects": {"/x": {"mcpServers": {"from-project": {"command": "ignored"}}}},
          "mcpServers": {
            "Jira Cloud": {
              "type": "stdio",
              "command": "npx",
              "args": ["-y", "jira-mcp"],
              "env": {"JIRA_TOKEN": "sk-literal", "REGION": "${REGION_KEY}", "EMPTY": ""}
            },
            "web": {
              "type": "http",
              "url": "https://x.dev/mcp",
              "headers": {"Authorization": "Bearer literal-token", "X-Api-Key": "${KEY}", "x_api_key": "another"}
            },
            "old": {"type": "sse", "url": "https://x.dev/sse"},
            "taken": {"command": "c"}
          }
        }
        """#

    private func write(_ text: String, in temp: TempFolder) throws -> URL {
        let file = temp.url.appending(path: "claude.json")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    @Test func readsTopLevelServersMovingValuesOutOfTheSettings() async throws {
        let temp = try TempFolder()
        let result = try await ConnectionImporter.read(file: try write(Self.settings, in: temp), taken: ["taken"])

        #expect(result.connections.map(\.connection.name) == ["jira-cloud", "web"])

        let jira = try #require(result.connections.first)
        guard case .mcpStdio(let server) = jira.connection.kind else {
            Issue.record("Not stdio")
            return
        }
        #expect(server.command == "npx")
        #expect(server.args == ["-y", "jira-mcp"])
        #expect(server.env == ["JIRA_TOKEN": "${JIRA_TOKEN}", "REGION": "${REGION_KEY}", "EMPTY": ""])
        #expect(jira.secrets.values == ["JIRA_TOKEN": "sk-literal"])

        let web = try #require(result.connections.last)
        guard case .mcpHTTP(let http) = web.connection.kind else {
            Issue.record("Not HTTP")
            return
        }
        #expect(http.headers["Authorization"] == "${AUTHORIZATION}")
        #expect(http.headers["X-Api-Key"] == "${KEY}")
        #expect(http.headers["x_api_key"] == "${X_API_KEY}")
        #expect(web.secrets.values == ["AUTHORIZATION": "Bearer literal-token", "X_API_KEY": "another"])
    }

    @Test func aServerItCannotUseCostsOnlyItself() async throws {
        let temp = try TempFolder()
        let result = try await ConnectionImporter.read(file: try write(Self.settings, in: temp), taken: ["taken"])
        #expect(result.skipped.map(\.name) == ["old", "taken"])
        #expect(result.skipped.first?.reason.contains("type") == true)
        #expect(result.skipped.last?.reason.contains("already") == true)
    }

    @Test func aFileWithoutServersOffersNothing() async throws {
        let temp = try TempFolder()
        let result = try await ConnectionImporter.read(file: try write(#"{"numStartups":1}"#, in: temp))
        #expect(result == ConnectionImport(connections: [], skipped: []))
    }

    @Test func aBrokenOrMissingFileGivesAReason() async throws {
        let temp = try TempFolder()
        let broken = try write("{sk-literal", in: temp)
        await #expect(throws: ConnectionConfigError.self) { _ = try await ConnectionImporter.read(file: broken) }
        do {
            _ = try await ConnectionImporter.read(file: broken)
        } catch {
            #expect(!error.description.contains("sk-literal"))
        }
        await #expect(throws: ConnectionConfigError.self) {
            _ = try await ConnectionImporter.read(file: temp.url.appending(path: "none.json"))
        }
    }

    @Test func importingKeepsValuesInKeychainAndLeavesClaudesFileAlone() async throws {
        let temp = try TempFolder()
        let file = try write(Self.settings, in: temp)
        let before = try Data(contentsOf: file)
        let support = try TempFolder()
        let keychain = FakeKeychain()
        let config = ConnectionsConfig(folder: AppSupportFolder(url: support.url), keychain: keychain)

        let result = try await ConnectionImporter.read(file: file, taken: ["taken"])
        for connection in result.connections {
            try await config.add(connection)
        }

        #expect(try Data(contentsOf: file) == before)
        #expect(
            keychain.items == [
                "jira-cloud/JIRA_TOKEN": "sk-literal",
                "web/AUTHORIZATION": "Bearer literal-token",
                "web/X_API_KEY": "another",
            ]
        )
        let live = try String(contentsOf: support.url.appending(path: ConnectionsConfig.fileName), encoding: .utf8)
        #expect(!live.contains("sk-literal"))
        #expect(!live.contains("literal-token"))
        #expect(live.contains("${JIRA_TOKEN}"))
        // Imported by the user's own click, so it runs at once.
        #expect(await config.snapshot().entries.allSatisfy { $0.change == nil })

        await #expect(throws: ConnectionsConfigError.nameTaken("web")) {
            try await config.add(try #require(result.connections.last))
        }
    }

    @Test func anImportWhoseNameWasTakenMeanwhileLeavesNoValue() async throws {
        let support = try TempFolder()
        let keychain = FakeKeychain()
        let config = ConnectionsConfig(folder: AppSupportFolder(url: support.url), keychain: keychain)
        let saved = Latch()
        keychain.holdStores(of: "srv/TOKEN", until: saved)
        let imported = Self.imported(values: ["TOKEN": "value"])
        let adding = Task { try await config.add(imported) }
        #expect(await eventually { keychain.items["srv/TOKEN"] != nil })

        await #expect(throws: ConnectionsConfigError.nameTaken("srv")) { try await config.add(imported) }
        try await config.editFile(imported.connection)
        saved.open()

        await #expect(throws: ConnectionsConfigError.nameTaken("srv")) { try await adding.value }
        #expect(keychain.items.isEmpty)
    }

    @Test func anImportKeychainRefusedTakesBackTheValuesItWrote() async throws {
        let support = try TempFolder()
        let keychain = FakeKeychain()
        let config = ConnectionsConfig(folder: AppSupportFolder(url: support.url), keychain: keychain)
        keychain.failStores(of: "srv/B", with: .needsPermission)

        await #expect(throws: ConnectionsConfigError.secrets(.keychain(.needsPermission))) {
            try await config.add(Self.imported(values: ["A": "a", "B": "b"]))
        }

        #expect(keychain.items.isEmpty)
        #expect(await config.snapshot().entries.isEmpty)
    }

    private static func imported(values: [String: String]) -> ImportedConnection {
        let env = Dictionary(uniqueKeysWithValues: values.keys.map { ($0, "${\($0)}") })
        let server = MCPStdioServer(command: "c", args: [], env: env)
        return ImportedConnection(
            connection: Connection(name: "srv", kind: .mcpStdio(server)),
            secrets: ConnectionSecretSet(values: values)
        )
    }

    @Test func anImportedConnectionPrintsNoValue() async throws {
        let temp = try TempFolder()
        let result = try await ConnectionImporter.read(file: try write(Self.settings, in: temp))
        var dumped = ""
        dump(result, to: &dumped)
        #expect(!dumped.contains("sk-literal"))
        #expect(!String(describing: result).contains("sk-literal"))
    }

    @Test func theDefaultFileIsUnderTheGivenHome() {
        let home = URL(filePath: "/tmp/home", directoryHint: .isDirectory)
        let file = ClaudeFolders.userSettingsFile(environment: [:], home: home)
        #expect(file.path(percentEncoded: false) == "/tmp/home/.claude.json")
        let moved = ClaudeFolders.userSettingsFile(environment: ["CLAUDE_CONFIG_DIR": "/tmp/config"], home: home)
        #expect(moved.path(percentEncoded: false) == "/tmp/config/.claude.json")
    }
}
