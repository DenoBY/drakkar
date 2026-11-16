import DrakkarModel
import Foundation
import Testing

@testable import DrakkarCore

@Suite("Who reaches a connection: its folder's projects and its own, Scratch, automations")
struct ConnectionReachTests {
    private static let primrose = "/Users/dev/Projects/primrose"
    private static let shop = "/Users/dev/Projects/shop"
    private static let drakkar = "/Users/dev/Projects/drakkar"

    /// tracker and DEPLOY_TOKEN bound to nobody, ZABBIX_TOKEN to Primrose and Scratch; the folder primrose to Primrose,
    /// its landing to Shop besides, its DB_PASSWORD only through the folder.
    private func snapshot() -> ConnectionsSnapshot {
        let server = SSHServer(host: "h", user: "u", key: .stored)
        let connections = [
            Connection(name: "tracker", kind: .ssh(server)),
            Connection(name: "DEPLOY_TOKEN", kind: .secret),
            Connection(name: "ZABBIX_TOKEN", kind: .secret),
            Connection(name: "primrose.landing", kind: .ssh(server)),
            Connection(name: "primrose.DB_PASSWORD", kind: .secret),
        ]
        return ConnectionsSnapshot(
            entries: connections.map { ConnectionEntry(name: $0.name, current: $0, allowed: $0) },
            folders: [ConnectionFolder(name: "primrose", connections: ["primrose.landing", "primrose.DB_PASSWORD"])],
            bindings: ConnectionBindings(
                folders: ["primrose": ConnectionBinding(projects: [Self.primrose])],
                connections: [
                    "ZABBIX_TOKEN": ConnectionBinding(projects: [Self.primrose + "/"], scratch: true),
                    "primrose.landing": ConnectionBinding(projects: [Self.shop]),
                ]
            )
        )
    }

    @Test("A connection's binding is its folder's and its own together")
    func union() {
        let shown = snapshot()
        #expect(shown.binding(of: "primrose.landing") == ConnectionBinding(projects: [Self.primrose, Self.shop]))
        #expect(shown.binding(of: "primrose.DB_PASSWORD") == ConnectionBinding(projects: [Self.primrose]))
        #expect(shown.binding(of: "tracker").isEmpty)
    }

    @Test("An agent gets only what is bound to its project or to Scratch; nothing is given by default")
    func agents() {
        let shown = snapshot()
        let primrose = ConnectionReach.agent(.project(Self.primrose))
        let shop = ConnectionReach.agent(.project(Self.shop + "/"))
        let drakkar = ConnectionReach.agent(.project(Self.drakkar))
        #expect(shown.reaches("primrose.landing", as: primrose))
        #expect(shown.reaches("primrose.landing", as: shop))
        #expect(!shown.reaches("primrose.landing", as: drakkar))
        #expect(shown.reaches("primrose.DB_PASSWORD", as: primrose))
        #expect(!shown.reaches("primrose.DB_PASSWORD", as: shop))
        #expect(shown.reaches("ZABBIX_TOKEN", as: primrose))
        #expect(shown.reaches("ZABBIX_TOKEN", as: .agent(.scratch)))
        #expect(!shown.reaches("ZABBIX_TOKEN", as: shop))
        for agent in [primrose, shop, drakkar, .agent(.scratch)] {
            #expect(!shown.reaches("tracker", as: agent))
            #expect(!shown.reaches("DEPLOY_TOKEN", as: agent))
        }
        #expect(!shown.reaches("primrose.landing", as: .agent(.scratch)))
    }

    @Test("An automation may take what is bound to nobody or to its project; not another's, not Scratch's alone")
    func automations() {
        var shown = snapshot()
        for project in [Self.primrose, Self.shop, Self.drakkar, nil] {
            #expect(shown.reaches("tracker", as: .project(project)))
            #expect(shown.reaches("DEPLOY_TOKEN", as: .project(project)))
        }
        #expect(shown.reaches("primrose.landing", as: .project(Self.shop)))
        #expect(!shown.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(!shown.reaches("primrose.landing", as: .project(nil)))
        #expect(shown.reaches("ZABBIX_TOKEN", as: .project(Self.primrose)))
        #expect(!shown.reaches("ZABBIX_TOKEN", as: .project(Self.shop)))

        shown.bindings = shown.bindings.binding(connection: "tracker", to: ConnectionBinding(scratch: true))
        #expect(!shown.reaches("tracker", as: .project(Self.primrose)))
        #expect(!shown.reaches("tracker", as: .project(nil)))
        #expect(shown.reaches("tracker", as: .everything))

        let tools = ["web-search", "tracker.search", "primrose.landing.exec"]
        let refused = shown.unreachable(tools: tools, secretFrom: nil, projectPath: Self.shop)
        #expect(refused?.connection == "tracker")
        #expect(refused?.binding == ConnectionBinding(scratch: true))
        #expect(shown.unreachable(tools: ["primrose.landing.exec"], secretFrom: nil, projectPath: Self.shop) == nil)
        #expect(shown.unreachable(tools: [], secretFrom: "ZABBIX_TOKEN", projectPath: Self.shop)?.connection
            == "ZABBIX_TOKEN")
    }

    @Test("Bindings follow renames of connections and of their folder")
    func renames() {
        let bindings = snapshot().bindings.renamed(
            connections: [ConnectionRename(from: "primrose.landing", to: "acme.landing")],
            folder: ConnectionRename(from: "primrose", to: "acme")
        )
        #expect(bindings.folder("acme") == ConnectionBinding(projects: [Self.primrose]))
        #expect(bindings.binding(of: "acme.landing") == ConnectionBinding(projects: [Self.primrose, Self.shop]))
        #expect(bindings.folder("primrose").isEmpty)
    }

    @Test("Two plain secrets of one name clash only for the agents both reach, and those get neither")
    func envClashes() {
        var shown = snapshot()
        let shop = Connection(name: "ZABBIX_TOKEN", kind: .secret)
        _ = shop
        shown.entries.append(
            ConnectionEntry(
                name: "primrose.ZABBIX_TOKEN",
                current: Connection(name: "primrose.ZABBIX_TOKEN", kind: .secret),
                allowed: Connection(name: "primrose.ZABBIX_TOKEN", kind: .secret)
            )
        )
        let clashes = shown.envClashes(of: "ZABBIX_TOKEN")
        #expect(clashes.map(\.other) == ["primrose.ZABBIX_TOKEN"])
        #expect(clashes.first?.agents == ConnectionBinding(projects: [Self.primrose]))
        #expect(shown.envClashes(of: "DEPLOY_TOKEN").isEmpty)

        let primrose = ConnectionEnv.pick(shown.envSecrets, for: .project(Self.primrose), by: ConnectionReach.key)
        #expect(primrose.connections == ["DB_PASSWORD": "primrose.DB_PASSWORD"])
        #expect(primrose.clashes == ["ZABBIX_TOKEN": ["ZABBIX_TOKEN", "primrose.ZABBIX_TOKEN"]])
        let scratch = ConnectionEnv.pick(shown.envSecrets, for: .scratch, by: ConnectionReach.key)
        #expect(scratch.connections == ["ZABBIX_TOKEN": "ZABBIX_TOKEN"])
        #expect(scratch.clashes.isEmpty)
        let shopAgents = ConnectionEnv.pick(shown.envSecrets, for: .project(Self.shop), by: ConnectionReach.key)
        #expect(shopAgents.connections.isEmpty)
    }

    @Test("A binding's words read back, a root and Scratch apart")
    func words() throws {
        let binding = ConnectionBinding(projects: [Self.shop, Self.primrose], scratch: true)
        #expect(binding.words == [Self.primrose, Self.shop, "scratch"])
        let again = try JSONDecoder().decode(ConnectionBinding.self, from: JSONEncoder().encode(binding))
        #expect(again == binding)
        #expect(ConnectionBinding(words: ["relative", "scratch"]) == ConnectionBinding(scratch: true))
    }
}
