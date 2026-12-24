import DrakkarModel
import Foundation
import Testing

@testable import DrakkarProtocol

@Suite("connectionBook.* on the wire: each call, the view and its refusal come back as they went")
struct ConnectionBookCallCodingTests {
    private static let tracker = Connection(
        name: "ops.tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "https://tracker.example/mcp", headers: ["Authorization": "Bearer ${TOKEN}"]))
    )
    private static let box = Connection(
        name: "box",
        kind: .ssh(SSHServer(host: "h", port: 2222, user: "u", key: .stored))
    )

    @Test("Each call has its method, changes what it should and decodes as it was encoded")
    func calls() throws {
        let value = SecretValue("v")
        let calls: [ConnectionBookCall: String] = [
            .view: "connectionBook.view",
            .secretsSet(secrets: ["ops.tracker": ["TOKEN"]]): "connectionBook.secretsSet",
            .save(connection: Self.tracker, replacing: nil): "connectionBook.save",
            .allow(name: "box", shown: Self.box): "connectionBook.allow",
            .rename(name: "box", to: "ops.box"): "connectionBook.rename",
            .addFolder(name: "ops", moving: nil): "connectionBook.folder.add",
            .renameFolder(name: "ops", to: "dev"): "connectionBook.folder.rename",
            .deleteFolder(name: "dev"): "connectionBook.folder.delete",
            .file(connection: "box", folder: "ops"): "connectionBook.file",
            .move(item: .folder("ops"), place: ConnectionListPlace(before: .connection("box"))): "connectionBook.move",
            .bind(target: .connection("box"), binding: ConnectionBinding(projects: ["/p"])): "connectionBook.bind",
            .delete(name: "box"): "connectionBook.delete",
            .undoDelete(name: "box"): "connectionBook.undoDelete",
            .setValues(connection: "box", values: ["K": value]): "connectionBook.values.set",
            .stageAdditions(additions: [ConnectionAddition(connection: Self.tracker, values: ["TOKEN": value])]):
                "connectionBook.stage.add",
            .stageKey(connection: Self.box, replacing: Self.box, values: [SSHServer.keySecretName: value]):
                "connectionBook.stage.key",
            .commit(staging: UUID()): "connectionBook.stage.commit",
            .takeBack(staging: UUID()): "connectionBook.stage.takeBack",
            .allowRequest(shown: Self.shown, users: [ConnectionUser(name: "Nightly", projectPath: "/p")]):
                "connectionBook.request.allow",
            .declineRequest(shown: Self.shown): "connectionBook.request.decline",
            .importConnection(connection: Self.tracker, values: ["TOKEN": value]): "connectionBook.import",
            .noteCalls(
                calls: ["box": ConnectionCallRecord(at: Date(timeIntervalSince1970: 7), failure: .keyNotAccepted)],
                machine: "HardBox"
            ): "connectionBook.calls.note",
        ]
        for (call, method) in calls {
            #expect(call.method == method)
            #expect(call.changesState == !(call == .view || method == "connectionBook.secretsSet"))
            let wire = try RPCCoding.encodeWhole(call)
            #expect(try RPCCoding.decoder.decode(ConnectionBookCall.self, from: Data(wire)) == call)
        }
    }

    @Test("A value goes as its bare string, only into the engine")
    func valueOnTheWire() throws {
        let wire = try RPCCoding.encodeWhole(SecretValue("sk_1"))
        #expect(String(bytes: wire, encoding: .utf8) == #""sk_1""#)
    }

    @Test("The view comes back whole: entries, folders, order, bindings, problem and requests")
    func view() throws {
        let view = ConnectionsSnapshot(
            entries: [
                ConnectionEntry(name: "ops.tracker", current: Self.tracker, allowed: nil),
                ConnectionEntry(name: "box", current: nil, allowed: Self.box),
            ],
            fileProblem: ConnectionConfigError(message: "Broken.", fix: "Fix it."),
            fileChanged: Date(timeIntervalSince1970: 5),
            folders: [ConnectionFolder(name: "ops", connections: ["ops.tracker"])],
            order: [.connection("box"), .folder("ops")],
            bindings: ConnectionBindings().binding(connection: "box", to: ConnectionBinding(projects: ["/p"])),
            requests: [Self.shown.request]
        )
        let wire = try RPCCoding.encodeWhole(view)
        #expect(try RPCCoding.decoder.decode(ConnectionsSnapshot.self, from: Data(wire)) == view)
    }

    private static let shown = ShownConnectionRequest(
        ConnectionRequest(
            by: AgentChangeAuthor(agent: .claude, place: "shop", savedAt: Date(timeIntervalSince1970: 3)),
            ConnectionChange(connection: "box", kind: .save(box))
        ),
        over: ConnectionEntry(name: "box", current: box, allowed: nil)
    )

    @Test("A refusal of the book keeps its words")
    func refusal() throws {
        let error = HostError.connections(.nameTaken("box"))
        let wire = try RPCCoding.encodeWhole(error)
        let read = try RPCCoding.decoder.decode(HostError.self, from: Data(wire))
        #expect(read == error)
        #expect(read.sentence == "There is already a connection box. Choose another name.")
    }
}
