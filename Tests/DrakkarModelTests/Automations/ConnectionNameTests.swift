import DrakkarModel
import Foundation
import Testing

@Suite("A connection's full name")
struct ConnectionNameTests {
    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
    }

    private func secret(_ name: String) -> Connection {
        Connection(name: name, kind: .secret)
    }

    @Test("A full name splits at its dot into a folder and a name; a plain secret goes in its own name")
    func parts() {
        #expect(ConnectionName.full("landing", in: "primrose") == "primrose.landing")
        #expect(ConnectionName.full("landing", in: nil) == "landing")
        #expect(ConnectionName.folder(of: "primrose.landing") == "primrose")
        #expect(ConnectionName.folder(of: "landing") == nil)
        #expect(ConnectionName.short(of: "primrose.landing") == "landing")
        #expect(ConnectionName.shown("primrose.API_KEY") == "primrose/API_KEY")
        #expect(ConnectionName.flat("primrose.landing") == "primrose_landing")
        #expect(ConnectionEnv.variable(of: "primrose.API_KEY") == "API_KEY")
        #expect(ConnectionEnv.variable(of: "drakkar-site.API_KEY") == "API_KEY")
        #expect(ConnectionEnv.variable(of: "API_KEY") == "API_KEY")
        #expect(secret("primrose.API_KEY").secretNames == ["API_KEY"])
        #expect(secret("primrose.API_KEY").shortName == "API_KEY" && secret("primrose.API_KEY").folder == "primrose")
    }

    @Test("A folder's name is what was typed made kebab-case, as a connection's; a blank one is none")
    func folderNames() {
        #expect(ConnectionName.folderName(from: "My servers", folding: { $0.lowercased() }) == "my-servers")
        #expect(ConnectionName.folderName(from: "  Edge boxes ", folding: { $0.lowercased() }) == "edge-boxes")
        #expect(ConnectionName.folderName(from: "primrose", folding: { $0.lowercased() }) == "primrose")
        #expect(ConnectionName.folderName(from: "   ", folding: { $0.lowercased() }) == nil)
        #expect(ConnectionFolder.cleanName("Prod", folding: { $0.lowercased() }) == "prod")
    }

    @Test("A full name holds valid parts, and a plain secret's env name must be one too")
    func validity() {
        #expect(ConnectionName.isValid("primrose.landing", kind: ssh("x").kind))
        #expect(!ConnectionName.isValid("a.b.c", kind: ssh("x").kind))
        #expect(!ConnectionName.isValid("-a.b", kind: ssh("x").kind))
        #expect(ConnectionName.isValid("primrose.API_KEY", kind: .secret))
        #expect(ConnectionName.isValid("1password.API_KEY", kind: .secret))
        #expect(!ConnectionName.isValid("primrose.my-key", kind: .secret))
    }

    @Test("Names are unique within a folder or the top level, where no folder's name and no Drakkar's own goes")
    func scopes() {
        let all = [ssh("prod"), ssh("primrose.prod"), ssh("primrose.landing"), secret("primrose.API_KEY")]
        let folders = ["primrose", "empty"]
        func problem(_ name: String, _ kind: ConnectionKind) -> ConnectionNameProblem? {
            ConnectionName.problem(naming: name, kind: kind, among: all, folders: folders)
        }
        let server = ssh("x").kind
        #expect(problem("drakkar-site.prod", server) == nil)
        #expect(problem("prod", server) == .connectionExists("prod"))
        #expect(problem("primrose.prod", server) == .folderHas(folder: "primrose", name: "prod"))
        #expect(problem("Primrose", server) == .folderExists("Primrose"))
        #expect(problem("empty", server) == .folderExists("empty"))
        #expect(problem("drakkar", server) == .reserved("drakkar"))
        #expect(problem("drakkar.x", server) == .reserved("drakkar"))
        #expect(problem("prod.x", server) == .connectionExists("prod"))
        #expect(
            problem("primrose_landing", server) == .sameForAgents(other: "primrose.landing", as: "primrose_landing")
        )
        // Two secrets of one name in two folders may be: an agent that gets both gets neither.
        #expect(problem("API_KEY", .secret) == nil)
        #expect(problem("primrose_landing", .secret) == nil)
        #expect(
            ConnectionNameProblem.folderHas(folder: "primrose", name: "prod").description
                == "primrose already has prod"
        )
    }

    @Test("A move, a folder's name and a folder's delete are checked against the names they give")
    func folderChanges() {
        let all = [ssh("prod"), ssh("primrose.prod"), ssh("primrose.landing"), secret("acme.API_KEY")]
        let folders = ["primrose", "acme"]
        #expect(
            ConnectionName.moveProblem(of: "prod", to: "primrose", connections: all, folders: folders)
                == .folderHas(folder: "primrose", name: "prod")
        )
        #expect(ConnectionName.moveProblem(of: "primrose.landing", to: nil, connections: all, folders: folders) == nil)
        #expect(ConnectionName.moveProblem(of: "prod", to: nil, connections: all, folders: folders) == nil)
        #expect(
            ConnectionName.folderProblem("prod", connections: all, folders: folders) == .connectionExists("prod")
        )
        #expect(ConnectionName.folderProblem("drakkar", connections: all, folders: folders) == .reserved("drakkar"))
        #expect(ConnectionName.folderProblem("ACME", connections: all, folders: folders) == .folderExists("ACME"))
        #expect(ConnectionName.folderProblem("acme", renaming: "acme", connections: all, folders: folders) == nil)
        #expect(ConnectionName.folderProblem("stage", renaming: "primrose", connections: all, folders: folders) == nil)
        let removal = ConnectionName.removalProblem(of: "primrose", connections: all, folders: folders)
        #expect(removal?.name == "prod" && removal?.problem == .connectionExists("prod"))
        #expect(ConnectionName.removalProblem(of: "acme", connections: all, folders: folders) == nil)
    }

    @Test("The folders a connection's name starts with file it, after those the file keeps")
    func derivedFolders() {
        let folders = ConnectionFolder.derived(
            [
                ConnectionFolder(name: "primrose", connections: ["primrose.prod", "landing", "acme.x"]),
                ConnectionFolder(name: "empty"),
            ],
            connections: [ssh("primrose.landing"), ssh("primrose.prod"), ssh("acme.x"), ssh("top")]
        )
        #expect(
            folders == [
                ConnectionFolder(name: "primrose", connections: ["primrose.prod", "primrose.landing"]),
                ConnectionFolder(name: "empty"),
                ConnectionFolder(name: "acme", connections: ["acme.x"]),
            ]
        )
    }

    @Test("A tool's name splits after a folder's connection when its first part is a folder")
    func toolNames() {
        #expect(
            AutomationToolName("primrose.landing.exec", folders: ["primrose"])
                == .server(name: "primrose.landing", tool: "exec")
        )
        #expect(
            AutomationToolName("tracker.search.v2", folders: ["primrose"])
                == .server(name: "tracker", tool: "search.v2")
        )
        #expect(AutomationToolName("primrose.landing.exec") == .server(name: "primrose", tool: "landing.exec"))
        #expect(AutomationToolName.server(name: "primrose.landing", tool: "exec").name == "primrose.landing.exec")
    }
}
