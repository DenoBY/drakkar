import Foundation
import Testing

@testable import DrakkarModel

@Suite("Who reaches a connection: its folder's projects and its own, Scratch, automations")
struct ConnectionReachTests {
    private static let primrose = "/Users/dev/Projects/primrose"
    private static let shop = "/Users/dev/Projects/shop"
    private static let drakkar = "/Users/dev/Projects/drakkar"

    /// tracker and DEPLOY_TOKEN bound to nobody, ZABBIX_TOKEN to Primrose; the folder primrose to Primrose, its landing
    /// to Shop besides, its DB_PASSWORD only through the folder.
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
                    "ZABBIX_TOKEN": ConnectionBinding(projects: [Self.primrose + "/"]),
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

    @Test("A project's agent gets only what is bound to its project, nothing by default; Scratch's gets everything")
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
        #expect(!shown.reaches("ZABBIX_TOKEN", as: shop))
        for agent in [primrose, shop, drakkar] {
            #expect(!shown.reaches("tracker", as: agent))
            #expect(!shown.reaches("DEPLOY_TOKEN", as: agent))
        }
        for name in shown.entries.map(\.name) {
            #expect(shown.reaches(name, as: .agent(.scratch)), "\(name)")
        }
    }

    @Test("An automation of a project takes only what is bound to its project; one of no project, everything")
    func automations() {
        let shown = snapshot()
        for project in [Self.primrose, Self.shop, Self.drakkar] {
            #expect(!shown.reaches("tracker", as: .project(project)))
            #expect(!shown.reaches("DEPLOY_TOKEN", as: .project(project)))
        }
        #expect(shown.reaches("primrose.landing", as: .project(Self.shop)))
        #expect(!shown.reaches("primrose.landing", as: .project(Self.drakkar)))
        #expect(shown.reaches("ZABBIX_TOKEN", as: .project(Self.primrose)))
        #expect(!shown.reaches("ZABBIX_TOKEN", as: .project(Self.shop)))
        for name in shown.entries.map(\.name) {
            #expect(shown.reaches(name, as: .project(nil)), "\(name)")
        }

        let tools = ["web-search", "tracker.search", "primrose.landing.exec"]
        let refused = shown.unreachable(tools: tools, projectPath: Self.shop)
        #expect(refused?.connection == "tracker")
        #expect(refused?.binding == ConnectionBinding.none)
        #expect(shown.unreachable(tools: ["primrose.landing.exec"], projectPath: Self.shop) == nil)
        #expect(shown.unreachable(tools: tools, projectPath: nil) == nil)
        #expect(
            shown.unreachable(tools: ["secret(ZABBIX_TOKEN)"], projectPath: Self.shop)?.connection
                == "ZABBIX_TOKEN"
        )
    }

    @Test("An agent of a project files a connection only into a folder bound to no one or to its project")
    func filing() {
        var shown = snapshot()
        shown.bindings = shown.bindings.binding(folder: "ops", to: ConnectionBinding(projects: [Self.shop]))
        let primrose = ConnectionReach.filing(at: URL(filePath: Self.primrose + "/", directoryHint: .isDirectory))
        #expect(shown.reaches(folder: "primrose", as: primrose))
        #expect(shown.reaches(folder: "empty", as: primrose))
        #expect(!shown.reaches(folder: "ops", as: primrose))
    }

    @Test("Bound to all projects: every project's agents and automations get it, no agent files into such a folder")
    func allProjects() {
        var shown = snapshot()
        let all = ConnectionBinding(projects: [Self.shop], allProjects: true)
        shown.bindings = shown.bindings.binding(connection: "tracker", to: all).binding(folder: "primrose", to: all)
        for project in [Self.primrose, Self.shop, Self.drakkar, "/added/later"] {
            for name in ["tracker", "primrose.landing", "primrose.DB_PASSWORD"] {
                #expect(shown.reaches(name, as: .agent(.project(project))), "\(name) \(project)")
                #expect(shown.reaches(name, as: .project(project)), "\(name) \(project)")
            }
            #expect(!shown.reaches("DEPLOY_TOKEN", as: .agent(.project(project))))
            #expect(!shown.reaches(folder: "primrose", as: .filing(project)))
        }
        #expect(shown.reaches(folder: "primrose", as: .everything))
        #expect(all.setting(allProjects: false) == ConnectionBinding(projects: [Self.shop]))
        #expect(all.keyed == all)
    }

    @Test("An agent of a project uses a connection of all projects but neither changes, deletes nor adds to it")
    func allProjectsAreTheUsersToChange() {
        var shown = snapshot()
        let all = ConnectionBinding(allProjects: true)
        shown.bindings = shown.bindings.binding(connection: "tracker", to: all).binding(folder: "primrose", to: all)
        let rules = ConnectionToolRules(snapshot: shown, caller: .project(Self.primrose)) { $0.lowercased() }
        #expect(rules.reaches("tracker"))
        #expect(throws: AutomationToolRefusal.self) { try rules.checkOwn("tracker") }
        #expect(throws: AutomationToolRefusal.self) { try rules.deleted(["name": "tracker"]) }
        let added: [String: JSONValue] = ["name": "NEW_TOKEN", "kind": "secret", "folder": "primrose"]
        let refusal = #expect(throws: AutomationToolRefusal.self) { try rules.saveRequest(added) }
        #expect(refusal?.message.hasPrefix("primrose is a folder of every project: only the user adds to it") == true)
    }

    @Test("Two secrets of one name clash for the projects both reach: all of them, or the other's when one is for all")
    func allProjectsClash() {
        var shown = snapshotOfSameNames()
        let all = ConnectionBinding(allProjects: true)
        shown.bindings = shown.bindings.binding(connection: "ZABBIX_TOKEN", to: all)
        #expect(
            shown.envClashes(of: "ZABBIX_TOKEN").first?.binding == ConnectionBinding(projects: [Self.primrose])
        )
        #expect(
            shown.envClashes(of: "primrose.ZABBIX_TOKEN").first?.binding
                == ConnectionBinding(projects: [Self.primrose])
        )
        shown.bindings = shown.bindings.binding(folder: "primrose", to: all)
        #expect(shown.envClashes(of: "ZABBIX_TOKEN").first?.binding == all)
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
        let left = ConnectionBindings(
            folders: ["ops": ConnectionBinding(allProjects: true)],
            connections: ["edge": ConnectionBinding(allProjects: true)]
        ).renamed(
            connections: [ConnectionRename(from: "tracker", to: "edge")],
            folder: ConnectionRename(from: "empty", to: "ops")
        )
        #expect(left.isEmpty)
    }

    /// The snapshot with primrose.ZABBIX_TOKEN and primrose.ANTHROPIC_API_KEY in the folder primrose, and
    /// ANTHROPIC_API_KEY and HTTPS_PROXY bound to nobody.
    private func snapshotOfSameNames() -> ConnectionsSnapshot {
        var shown = snapshot()
        for name in ["primrose.ZABBIX_TOKEN", "primrose.ANTHROPIC_API_KEY", "ANTHROPIC_API_KEY", "HTTPS_PROXY"] {
            let secret = Connection(name: name, kind: .secret)
            shown.entries.append(ConnectionEntry(name: name, current: secret, allowed: secret))
        }
        return shown
    }

    @Test("Two plain secrets of one name clash for the projects both are bound to and for Scratch; those get neither")
    func envClashes() {
        let shown = snapshotOfSameNames()
        let clashes = shown.envClashes(of: "ZABBIX_TOKEN")
        #expect(clashes.map(\.other) == ["primrose.ZABBIX_TOKEN"])
        #expect(clashes.first?.binding == ConnectionBinding(projects: [Self.primrose]))
        #expect(clashes.first?.scratch == true)
        #expect(shown.envClashes(of: "DEPLOY_TOKEN").isEmpty)

        let primrose = ConnectionEnv.pick(shown.envSecrets, for: .project(Self.primrose), by: ConnectionReach.key)
        #expect(
            primrose.connections == [
                "DB_PASSWORD": "primrose.DB_PASSWORD", "ANTHROPIC_API_KEY": "primrose.ANTHROPIC_API_KEY",
            ]
        )
        #expect(primrose.clashes == ["ZABBIX_TOKEN": ["ZABBIX_TOKEN", "primrose.ZABBIX_TOKEN"]])
        let shopAgents = ConnectionEnv.pick(shown.envSecrets, for: .project(Self.shop), by: ConnectionReach.key)
        #expect(shopAgents.connections.isEmpty)
    }

    @Test("Scratch gets every plain secret but those Claude Code keeps for itself; two of one name, neither")
    func scratchSecrets() {
        let shown = snapshotOfSameNames()
        let scratch = ConnectionEnv.pick(shown.envSecrets, for: .scratch, by: ConnectionReach.key)
        #expect(scratch.connections == ["DEPLOY_TOKEN": "DEPLOY_TOKEN", "DB_PASSWORD": "primrose.DB_PASSWORD"])
        #expect(scratch.clashes == ["ZABBIX_TOKEN": ["ZABBIX_TOKEN", "primrose.ZABBIX_TOKEN"]])
        #expect(shown.envClashes(of: "ANTHROPIC_API_KEY").isEmpty)
        #expect(shown.envClashes(of: "primrose.ANTHROPIC_API_KEY").isEmpty)
        #expect(!ConnectionEnv.reachesScratch("CLAUDE_CONFIG_DIR"))
        #expect(!ConnectionEnv.reachesScratch("https_proxy"))
        #expect(ConnectionEnv.reachesScratch("ZABBIX_TOKEN"))
        #expect(!ConnectionEnv.reachesScratch("ANTHROPIC_BASE_URL"))
        #expect(!ConnectionEnv.reachesScratch("CLAUDE_CODE_USE_BEDROCK"))
        #expect(!ConnectionEnv.reachesScratch("CLAUDE_CODE_OAUTH_TOKEN"))
        #expect(ConnectionEnv.reachesScratch("AWS_ACCESS_KEY_ID"))
        #expect(ConnectionEnv.reachesScratch("GOOGLE_APPLICATION_CREDENTIALS"))
    }

    @Test("A binding's words read back; an old word of Scratch reads and is gone")
    func words() throws {
        let binding = ConnectionBinding(projects: [Self.shop, Self.primrose])
        #expect(binding.words == [Self.primrose, Self.shop])
        let again = try JSONDecoder().decode(ConnectionBinding.self, from: JSONEncoder().encode(binding))
        #expect(again == binding)
        let all = ConnectionBinding(projects: [Self.shop], allProjects: true)
        #expect(all.words == ["*", Self.shop])
        #expect(ConnectionBinding(words: all.words) == all)
        let old = ConnectionBinding(words: ["relative", "scratch", Self.shop])
        #expect(old == ConnectionBinding(projects: [Self.shop]))
        let file = #"{"folders":{"ops":["scratch"]},"connections":{"tracker":["scratch",""# + Self.shop + #""]}}"#
        let read = try JSONDecoder().decode(ConnectionBindings.self, from: Data(file.utf8))
        #expect(read == ConnectionBindings(connections: ["tracker": ConnectionBinding(projects: [Self.shop])]))
    }
}
