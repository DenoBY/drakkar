import Foundation
import Testing

@testable import DrakkarCore

@Suite("Folders of connections bound to a project")
struct ConnectionReachTests {
    private static let primrose = "/Users/dev/Projects/primrose"
    private static let drakkar = "/Users/dev/Projects/drakkar"

    private func snapshot(live: String? = primrose, allowed: String? = nil) -> ConnectionsSnapshot {
        let names = ["tracker", "primrose.landing", "primrose.API_KEY", "staging.edge"]
        let server = SSHServer(host: "h", user: "u", key: .stored)
        let connections = names.map { Connection(name: $0, kind: .ssh(server)) }
        return ConnectionsSnapshot(
            entries: connections.map { ConnectionEntry(name: $0.name, current: $0, allowed: $0) },
            folders: [
                ConnectionFolder(
                    name: "primrose",
                    connections: ["primrose.landing", "primrose.API_KEY"],
                    project: live
                ),
                ConnectionFolder(name: "staging", connections: ["staging.edge"]),
            ],
            allowedProjects: allowed.map { ["primrose": $0] } ?? [:]
        )
    }

    @Test("A project reaches shared connections and its own folders; Scratch reaches all; no project only shared")
    func reachByProject() {
        let shown = snapshot()
        for name in ["tracker", "staging.edge"] {
            #expect(shown.reaches(name, as: .project(Self.drakkar)))
            #expect(shown.reaches(name, as: .project(nil)))
        }
        #expect(shown.reaches("primrose.landing", as: .project(Self.primrose)))
        #expect(shown.reaches("primrose.landing", as: .project(Self.primrose + "/")))
        #expect(!shown.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(!shown.reaches("primrose.landing", as: .project(nil)))
        #expect(shown.reaches("primrose.landing", as: .everything))
        #expect(shown.boundProject(of: "primrose.landing", against: .project(Self.drakkar)) == Self.primrose)
        #expect(shown.boundProject(of: "primrose.landing", against: .everything) == nil)
    }

    @Test("Either file's binding holds: one only the copy keeps, and two that differ keep out every project")
    func bothFilesCount() {
        let copyOnly = snapshot(live: nil, allowed: Self.primrose)
        #expect(!copyOnly.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(copyOnly.project(ofFolder: "primrose") == Self.primrose)

        let differ = snapshot(live: Self.drakkar, allowed: Self.primrose)
        #expect(!differ.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(!differ.reaches("primrose.landing", as: .project(Self.primrose)))
        #expect(differ.reaches("primrose.landing", as: .everything))
        #expect(differ.project(ofFolder: "primrose") == Self.primrose)
    }

    @Test("An automation's tools and secret_from of a folder bound elsewhere name the connection and its project")
    func unreachableOfAutomation() {
        let shown = snapshot()
        let tools = ["web-search", "tracker.search", "primrose.landing.exec"]
        let refused = shown.unreachable(tools: tools, secretFrom: nil, projectPath: Self.drakkar)
        #expect(refused?.connection == "primrose.landing")
        #expect(refused?.project == Self.primrose)
        #expect(shown.unreachable(tools: tools, secretFrom: nil, projectPath: Self.primrose) == nil)

        let secret = shown.unreachable(tools: [], secretFrom: "primrose.API_KEY", projectPath: nil)
        #expect(secret?.connection == "primrose.API_KEY")
        #expect(shown.unreachable(tools: ["staging.edge.exec"], secretFrom: "tracker", projectPath: nil) == nil)
    }

    @Test("A folder's project is kept through the list's changes and an old file's folders without one")
    func layoutKeepsProject() throws {
        var layout = ConnectionLayout.resolved(
            order: nil,
            folders: [ConnectionFolder(name: "primrose", connections: ["primrose.landing"], project: Self.primrose)],
            connections: [Connection(name: "primrose.landing", kind: .secret)]
        )
        layout.rename(.folder("primrose"), to: "acme")
        #expect(layout.folders.first?.project == Self.primrose)
        layout.bind(folder: "acme", to: nil)
        #expect(layout.folders.first?.project == nil)

        let old = #"{"name":"prod","connections":["prod.API_KEY"]}"#
        let read = try JSONDecoder().decode(ConnectionFolder.self, from: Data(old.utf8))
        #expect(read == ConnectionFolder(name: "prod", connections: ["prod.API_KEY"]))
        let bound = ConnectionFolder(name: "prod", project: Self.drakkar)
        let again = try JSONDecoder().decode(ConnectionFolder.self, from: JSONEncoder().encode(bound))
        #expect(again == bound)
    }
}
