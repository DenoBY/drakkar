import Foundation
import Testing

@testable import DrakkarModel

@Suite("The connections an agent's instructions list")
struct ConnectionCatalogTests {
    @Test("A head, then a row each: name and kind only; no connections, no lines")
    func lines() {
        let entries = [
            ConnectionCatalog.Entry(name: "prod", kind: .ssh),
            ConnectionCatalog.Entry(name: "tracker", kind: .mcp),
            ConnectionCatalog.Entry(name: "ZABBIX_TOKEN", kind: .secret),
        ]
        #expect(
            ConnectionCatalog.lines(of: entries, of: .project) == [
                "Connections of this project. Reach them only with connection_call; you have no keys for direct ssh. "
                    + "The list may be outdated: connection_list has the current one.",
                "- prod (SSH)",
                "- tracker (MCP)",
                "- ZABBIX_TOKEN (secret, in your environment)",
            ]
        )
        #expect(ConnectionCatalog.lines(of: entries, of: .scratch).first?.hasPrefix("Connections of Scratch.") == true)
        #expect(ConnectionCatalog.lines(of: [], of: .project).isEmpty)
    }

    @Test("A connection a server keeps reads as its kind, a secret by its variable, and no address")
    func synced() {
        let ssh = SyncedConnection(
            name: "primrose.prod",
            definition: ["name": "primrose.prod", "kind": "ssh", "host": "10.0.4.12", "user": "deploy"]
        )
        #expect(ConnectionCatalog.entry(of: ssh) == ConnectionCatalog.Entry(name: "primrose.prod", kind: .ssh))
        let secret = SyncedConnection(
            name: "primrose.API_KEY",
            definition: ["name": "primrose.API_KEY", "kind": "secret"]
        )
        #expect(ConnectionCatalog.entry(of: secret)?.name == "API_KEY")
        #expect(ConnectionCatalog.entry(of: SyncedConnection(name: "odd", definition: ["kind": "ftp"])) == nil)
    }

    @Test("The instructions of a project end with its connections, before the line on workspaces")
    func inInstructions() {
        var facts = WorkspaceToolInstructions(
            project: "shop",
            workspace: WorkspaceToolInstructions.Place(name: "main", isMain: true, branch: "main"),
            folder: URL(filePath: "/tmp/shop"),
            presetExamples: ".claude/"
        )
        #expect(!facts.text.contains("Connections of"))
        facts.connections = [ConnectionCatalog.Entry(name: "prod", kind: .ssh)]
        let lines = facts.text.split(separator: "\n").map(String.init)
        #expect(lines.suffix(3).first?.hasPrefix("Connections of this project.") == true)
        #expect(lines.suffix(2).first == "- prod (SSH)")
        #expect(lines.last == WorkspaceToolInstructions.workspacesLine)
    }
}
