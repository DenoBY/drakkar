import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@Suite("The order of the connections list")
struct ConnectionLayoutTests {
    private func http(_ name: String) -> Connection {
        Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: "https://x/mcp")))
    }

    private func ssh(_ name: String) -> Connection {
        Connection(name: name, kind: .ssh(SSHServer(host: "h", user: "u", key: .stored)))
    }

    private func secret(_ name: String) -> Connection {
        Connection(name: name, kind: .secret)
    }

    @Test("The list goes servers, SSH, secrets, each by name whatever the case")
    func sorted() {
        let names = ConnectionLayout.sorted([secret("TOKEN"), ssh("logs"), http("open"), http("chats")]).map(\.name)
        #expect(names == ["chats", "open", "logs", "TOKEN"])
    }

    @Test("A file from before the order was kept lists as it did: connections by kind and name, then folders by name")
    func earlierFile() {
        let folders = [
            ConnectionFolder(name: "stage", connections: ["charlie", "gone"]),
            ConnectionFolder(name: "Prod", connections: ["secret-b", "bravo"]),
            ConnectionFolder(name: "Empty"),
        ]
        let layout = ConnectionLayout.resolved(
            order: nil,
            folders: folders,
            connections: [secret("secret-b"), http("alpha"), http("bravo"), http("charlie"), secret("ZED")]
        )
        #expect(
            layout.order == [
                .connection("alpha"), .connection("ZED"), .folder("Empty"), .folder("Prod"), .folder("stage"),
            ]
        )
        #expect(layout.folders.map(\.connections) == [["charlie"], ["bravo", "secret-b"], []])
        #expect(layout.connectionNames == ["alpha", "ZED", "bravo", "secret-b", "charlie"])
    }

    @Test("A kept order stays; what it does not name comes last, what is gone or filed goes from the top level")
    func keptOrder() {
        let layout = ConnectionLayout.resolved(
            order: [.folder("Prod"), .connection("gone"), .connection("zulu"), .connection("bravo"), .folder("Prod")],
            folders: [ConnectionFolder(name: "Prod", connections: ["bravo"]), ConnectionFolder(name: "New")],
            connections: [http("bravo"), http("zulu"), http("alpha")]
        )
        #expect(layout.order == [.folder("Prod"), .connection("zulu"), .connection("alpha"), .folder("New")])
        #expect(layout.folder(of: "bravo") == "Prod")
    }

    @Test("A row moves between rows, into a folder before a row or at its end, out of it, and a folder with its rows")
    func moves() {
        var layout = ConnectionLayout(
            order: [.connection("tracker"), .connection("token"), .folder("Primrose")],
            folders: [ConnectionFolder(name: "Primrose", connections: ["prod", "landing"])]
        )
        layout.move(.connection("landing"), to: ConnectionListPlace(before: .connection("token")))
        #expect(
            layout.order == [.connection("tracker"), .connection("landing"), .connection("token"), .folder("Primrose")]
        )
        #expect(layout.folders[0].connections == ["prod"])

        layout.move(.connection("tracker"), to: ConnectionListPlace(folder: "Primrose", before: .connection("prod")))
        layout.move(.connection("token"), to: ConnectionListPlace(folder: "Primrose"))
        #expect(layout.folders[0].connections == ["tracker", "prod", "token"])
        #expect(layout.order == [.connection("landing"), .folder("Primrose")])

        layout.move(.folder("Primrose"), to: ConnectionListPlace(folder: "Primrose", before: .connection("landing")))
        #expect(layout.order == [.folder("Primrose"), .connection("landing")])
        #expect(layout.connectionNames == ["tracker", "prod", "token", "landing"])

        let out = layout.move(.connection("prod"), to: layout.place(under: "Primrose"))
        #expect(out)
        #expect(layout.order == [.folder("Primrose"), .connection("prod"), .connection("landing")])
        let beforeItself = layout.move(.connection("prod"), to: ConnectionListPlace(before: .connection("prod")))
        let whereItIs = layout.move(.connection("prod"), to: ConnectionListPlace(before: .connection("landing")))
        let gone = layout.move(.folder("Gone"), to: ConnectionListPlace())
        #expect(!beforeItself && !whereItIs && !gone)
    }

    @Test("Where an item stands names what follows it, and a connection put back there returns to it")
    func place() throws {
        var layout = ConnectionLayout(
            order: [.connection("a"), .folder("F"), .connection("b")],
            folders: [ConnectionFolder(name: "F", connections: ["c", "d"])]
        )
        #expect(layout.place(of: .connection("a")) == ConnectionListPlace(before: .folder("F")))
        #expect(layout.place(of: .connection("b")) == ConnectionListPlace())
        #expect(layout.place(of: .connection("c")) == ConnectionListPlace(folder: "F", before: .connection("d")))
        #expect(layout.place(of: .connection("x")) == nil)

        let place = layout.place(of: .connection("c"))
        layout.remove(.connection("c"))
        layout.move(.connection("c"), to: try #require(place))
        #expect(layout.folders[0].connections == ["c", "d"])
    }

    @Test("A deleted folder leaves its rows where it stood; a new folder comes last; renames keep the place")
    func folderChanges() {
        var layout = ConnectionLayout(
            order: [.connection("a"), .folder("F"), .connection("b")],
            folders: [ConnectionFolder(name: "F", connections: ["c", "d"])]
        )
        layout.rename(.folder("F"), to: "G")
        layout.rename(.connection("d"), to: "e")
        layout.rename(.connection("a"), to: "z")
        #expect(layout.order == [.connection("z"), .folder("G"), .connection("b")])
        #expect(layout.folders == [ConnectionFolder(name: "G", connections: ["c", "e"])])

        layout.remove(.folder("G"))
        #expect(layout.order == [.connection("z"), .connection("c"), .connection("e"), .connection("b")])
        #expect(layout.folders.isEmpty)
        layout.addFolder("New")
        #expect(layout.order.last == .folder("New"))
    }

    @Test("An item of the order reads and writes as an object naming what it is")
    func coding() throws {
        let order: [ConnectionListItem] = [.connection("prod"), .folder("prod")]
        let text = try #require(String(bytes: try JSONEncoder().encode(order), encoding: .utf8))
        #expect(text == #"[{"connection":"prod"},{"folder":"prod"}]"#)
        #expect(try JSONDecoder().decode([ConnectionListItem].self, from: Data(text.utf8)) == order)
    }
}
