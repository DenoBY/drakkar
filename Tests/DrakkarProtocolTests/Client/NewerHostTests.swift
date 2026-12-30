import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@Suite(.hangGuard)
struct NewerHostTests {
    private static let project = ProjectID()
    private static let place = WorkspaceAddress.main(project: project)

    struct List: Sendable, CustomTestStringConvertible {
        let method: String
        var key: String?
        var isStreamed = true
        let read: @Sendable (HostClient) async throws -> Int?

        var testDescription: String { [method, key].compactMap(\.self).joined(separator: " ") }
    }

    static let lists = [
        List(method: "notices.list", key: "notices", isStreamed: false) {
            try await HostNoticeList(client: $0).standing(after: nil).notices.count
        },
        List(method: "automation.list") { await HostAutomations(client: $0).listIfRead()?.count },
        List(method: "automation.runs") { await HostAutomations(client: $0).runs(of: UUID()).count },
        List(method: "automation.running", isStreamed: false) {
            await HostAutomations(client: $0).running()?.count
        },
        List(method: "inbox.list") { await HostInbox(client: $0).all()?.count },
        List(method: "projects.list", key: "projects") { try await HostProjects(client: $0).list().projects.count },
        List(method: "projects.list", key: "agents") { try await HostProjects(client: $0).list().agents.count },
        List(method: "projects.workspaces") { try await HostProjects(client: $0).workspaces(of: project).count },
        List(method: "projects.agentWorktrees") {
            try await HostProjects(client: $0).agentWorktrees(under: place).count
        },
        List(method: "places.list") { try await HostPlaces(client: $0).list().count },
        List(method: "backlog.load", key: "tasks") {
            await HostBacklogStorage(client: $0).load(project: "/projects/shop")?.tasks.count
        },
        List(method: "changes.list", key: "files") { try await HostChanges(client: $0).list(of: place).files.count },
        List(method: "conversations.list") { try await HostConversations(client: $0).list(.running).count },
    ]

    private static func newer(_ list: JSONValue, at key: String?) throws -> (list: JSONValue, known: Int) {
        guard let key else {
            let entries = try #require(list.arrayValue)
            return (.array(entries + [["planet": "Mars"]]), entries.count)
        }
        var fields = try #require(list.objectValue)
        let inner = try newer(try #require(fields[key]), at: nil)
        fields[key] = inner.list
        return (.object(fields), inner.known)
    }

    @Test("An entry a newer host adds costs only itself", arguments: lists)
    func unknownEntryIsLeftOut(_ list: List) async throws {
        let recorded = try #require(RecordedProtocol.all.first?.answers[list.method])
        let (answer, known) = try Self.newer(recorded, at: list.key)
        let host = TestHost()
        if list.isStreamed {
            await host.stream([try RPCCoding.encodeWhole(answer)], for: list.method)
        } else {
            await host.answer(list.method, with: answer)
        }
        #expect(known > 0)
        #expect(try await list.read(try await HostClientTests().connected(to: host)) == known)
    }

    @Test(
        "A list a phone reads with the types alone leaves out what it does not know",
        arguments: [("inbox.rows", "rows"), ("workspace.list", "work"), ("workspace.list", "renamed")]
    )
    func unknownEntryOfAType(method: String, key: String) throws {
        let recorded = try #require(RecordedProtocol.all.first?.answers[method])
        let (answer, known) = try Self.newer(recorded, at: key)
        let read = try answer.decode(Self.type(of: method))
        #expect(try JSONValue(encoding: read)[key]?.arrayValue?.count == known)
    }

    private static func type(of method: String) -> any (Codable & Sendable).Type {
        method == "inbox.rows" ? InboxPage.self : WorkspaceList.self
    }

    @Test func aWorktreeAndAServerNobodyKnowsAreLeftOut() throws {
        let list = try #require(RecordedProtocol.all.first?.answers["workspace.list"])
        let (inventory, known) = try Self.newer(try #require(list["inventory"]), at: "entries")
        #expect(try inventory.decode(Inventory.self).entries.count == known)

        let servers = try #require(RecordedProtocol.all.first?.snapshots["servers"])
        guard
            case .servers(let read) = HostEventBody(
                topic: .servers,
                kind: "state",
                payload: try Self.newer(servers, at: nil).list
            )
        else {
            Issue.record("Not read")
            return
        }
        #expect(read.count == servers.arrayValue?.count)
    }

    @Test func aTaskNobodyKnowsKeepsItsNumberAndIsNotRemoved() async throws {
        let recorded = try #require(RecordedProtocol.all.first?.answers["backlog.load"])
        let host = TestHost()
        await host.stream([try RPCCoding.encodeWhole(Self.newer(recorded, at: "tasks").list)], for: "backlog.load")
        let storage = HostBacklogStorage(client: try await HostClientTests().connected(to: host), delay: .zero)
        let backlog = try #require(await storage.load(project: "/projects/shop"))
        var changed = backlog
        #expect(try changed.add(title: "New", at: Date()).number == recorded["nextNumber"]?.intValue)
        let changes = BacklogChanges(from: backlog, to: changed)
        #expect(changes.tasks.count == 1 && changes.removedCreatedAt.isEmpty)
    }

    @Test("The host's own file is read whole or not at all: it writes back what it read")
    func theHostKeepsATaskItCannotRead() throws {
        let recorded = try #require(RecordedProtocol.all.first?.answers["backlog.load"])
        let file = try RPCCoding.encodeWhole(Self.newer(recorded, at: "tasks").list)
        #expect(throws: DecodingError.self) { try RPCCoding.decoder.decode(Backlog.self, from: Data(file)) }
    }
}
