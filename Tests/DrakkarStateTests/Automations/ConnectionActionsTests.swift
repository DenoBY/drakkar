import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What the page was told: the renames it followed and the problems shown in the panels.
@MainActor
private final class PageNotes {
    var renames: [ConnectionRename] = []
    var problems: [String: String] = [:]

    func actions(_ fixture: AutomationsFixture) -> ConnectionActions {
        ConnectionActions(
            store: fixture.connections,
            notices: fixture.app.noticeCenter,
            follow: { [self] in renames += $0 },
            tell: { [self] problem, name in problems[name] = problem }
        )
    }
}

@MainActor
@Suite("What Settings › Connections does to folders, moves and bindings", .hangGuard)
struct ConnectionActionsTests {
    private static let tracker = Connection(
        name: "tracker",
        kind: .mcpHTTP(MCPHTTPServer(url: "http://127.0.0.1:1/mcp"))
    )

    private static func errorTitle(_ fixture: AutomationsFixture) -> String? {
        let notice = fixture.app.noticeCenter.firstNotice { content in
            if case .message(let message) = content { message.tone == .error } else { false }
        }
        guard case .message(let message) = notice?.content else { return nil }
        return "\(message.title): \(message.detail ?? "")"
    }

    @Test("A blank or unchanged folder name closes the field, a taken one is refused, the rest is kept kebab-case")
    func folderNames() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let actions = PageNotes().actions(fixture)
        try await store.addFolder("prod")

        #expect(actions.folderName("  ", renaming: nil) == .closes)
        #expect(actions.folderName("prod", renaming: "prod") == .closes)
        #expect(actions.folderName("PROD", renaming: nil) == .refused("there is already a folder prod"))
        #expect(actions.folderName("Stage", renaming: "prod") == .gives(ConnectionFolder.cleanName("Stage") ?? ""))
        store.stop()
    }

    @Test("A folder's name another folder has in any case is refused, its own name in another case is not")
    func nameProblem() {
        let snapshot = ConnectionsSnapshot(
            entries: [
                ConnectionEntry(name: "tracker", current: Connection(name: "tracker", kind: .secret), allowed: nil)
            ],
            folders: [ConnectionFolder(name: "prod"), ConnectionFolder(name: "stage")]
        )
        let problem = { (name: String, renaming: String?) in
            ConnectionActions.folderNameProblem(name, renaming: renaming, snapshot: snapshot)
        }
        #expect(problem("prod", nil) == "there is already a folder prod")
        #expect(problem("stage", "prod") != nil)
        #expect(problem("PROD", "prod") == nil)
        #expect(problem("dev", nil) == nil)
        #expect(problem("tracker", nil) == "there is already a connection tracker")
        #expect(problem("drakkar", nil) == "drakkar is Drakkar’s own name")
    }

    @Test("Naming a new folder takes the connection it was made for, and the page follows the rename")
    func nameNewFolder() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let notes = PageNotes()
        let actions = notes.actions(fixture)
        try await store.save(Self.tracker, replacing: nil)

        try await actions.nameFolder("prod", renaming: nil, moving: "tracker")
        #expect(store.snapshot.folder(of: "prod.tracker") == "prod")
        #expect(notes.renames == [ConnectionRename(from: "tracker", to: "prod.tracker")])

        try await actions.nameFolder("stage", renaming: "prod", moving: nil)
        #expect(store.snapshot.folder(of: "stage.tracker") == "stage")
        #expect(notes.renames.last == ConnectionRename(from: "prod.tracker", to: "stage.tracker"))
        await #expect(throws: AutomationActionError.self) {
            try await actions.nameFolder("stage", renaming: nil, moving: nil)
        }
        store.stop()
    }

    @Test("A move onto a name taken in the folder is refused in the panel; a folder that can't empty stays, told so")
    func refusals() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let notes = PageNotes()
        let actions = notes.actions(fixture)
        try await store.save(Self.tracker, replacing: nil)
        try await store.addFolder("prod", moving: "tracker")
        try await store.save(Self.tracker, replacing: nil)

        #expect(actions.move("tracker", to: "prod") == nil)
        let refusal = try #require(actions.moveRefusal(of: "tracker", to: "prod"))
        #expect(notes.problems["tracker"] == "Couldn’t move: \(refusal). Rename one of them first.")
        #expect(store.entry(named: "tracker") != nil)

        #expect(actions.deleteFolder("prod") == nil)
        #expect(
            Self.errorTitle(fixture)
                == "Couldn’t delete prod: Its tracker would move up next to tracker. Rename one of them first."
        )
        #expect(store.snapshot.folders.map(\.name) == ["prod"])
        store.stop()
    }

    @Test("A folder deleted runs what the page keeps of it once its connections are out")
    func deleteFolder() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let notes = PageNotes()
        let actions = notes.actions(fixture)
        try await store.save(Self.tracker, replacing: nil)
        try await store.addFolder("prod", moving: "tracker")
        var isDone = false

        await actions.deleteFolder("prod") { isDone = true }?.value
        #expect(isDone)
        #expect(store.snapshot.folders.isEmpty)
        #expect(notes.renames.last == ConnectionRename(from: "prod.tracker", to: "tracker"))
        store.stop()
    }

    @Test("A move into a folder bound to another project asks while automations use it, then tells what stopped")
    func moveIntoBound() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let notes = PageNotes()
        let actions = notes.actions(fixture)
        let primrose = "/Users/dev/Projects/primrose"
        let shop = "/Users/dev/Projects/shop"
        try await store.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await store.save(try Connection.secret(name: "FREE"), replacing: nil)
        try await store.addFolder("primrose")
        try await store.bind(folder: "primrose", to: ConnectionBinding(projects: [primrose]), notifying: false)
        try await store.addFolder("shop", moving: "API_KEY")
        try await store.bind(folder: "shop", to: ConnectionBinding(projects: [shop]), notifying: false)
        _ = try await fixture.automations.create(
            Automation(id: UUID(), name: "Morning logs", projectPath: shop, tools: ["secret(shop.API_KEY)"]),
            prompt: "Read."
        )

        #expect(actions.move("FREE", to: "primrose") == nil)
        #expect(await eventually { store.entry(named: "primrose.FREE") != nil })

        let question = try #require(actions.move("shop.API_KEY", to: "primrose"))
        #expect(question.users == [ConnectionBindQuestion.User(name: "Morning logs", project: "shop")])
        #expect(store.entry(named: "shop.API_KEY") != nil)

        #expect(actions.askOrMove(question.move, stopping: question.users.map(\.name)) == nil)
        let isMove = { (content: NoticeContent) in
            if case .automation(.movedIntoBound) = content { true } else { false }
        }
        #expect(await eventually { fixture.app.noticeCenter.firstNotice(where: isMove) != nil })
        guard case .automation(.movedIntoBound(let move)) = fixture.app.noticeCenter.firstNotice(where: isMove)?.content
        else {
            Issue.record("No notice of the move")
            return
        }
        #expect(move.stopped == ["Morning logs"])
        #expect(move.connection == "primrose.API_KEY")
        #expect(notes.problems["shop.API_KEY"] == nil)
        store.stop()
    }

    @Test("Taking a folder from a project whose automations use it asks first; adding a project binds at once")
    func binding() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let actions = PageNotes().actions(fixture)
        let drakkar = "/Users/dev/Projects/drakkar"
        let primrose = "/Users/dev/Projects/primrose"
        try await store.save(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await store.addFolder("primrose", moving: "API_KEY")
        _ = try await fixture.automations.create(
            Automation(id: UUID(), name: "Morning logs", projectPath: drakkar, tools: ["secret(primrose.API_KEY)"]),
            prompt: "Read."
        )

        #expect(actions.toggleBinding(project: drakkar, of: .folder("primrose")) == nil)
        let own = ConnectionBinding(projects: [drakkar])
        #expect(await eventually { store.snapshot.bindings.folder("primrose") == own })
        #expect(actions.bind(.folder("primrose"), to: own) == nil)
        #expect(actions.toggleAllProjects(of: .folder("primrose")) == nil)
        #expect(await eventually { store.snapshot.bindings.folder("primrose").allProjects })
        #expect(store.bindingNames(of: store.snapshot.binding(of: "primrose.API_KEY")) == ["All projects"])
        #expect(actions.toggleAllProjects(of: .folder("primrose")) == nil)
        #expect(await eventually { store.snapshot.bindings.folder("primrose") == own })

        let question = actions.bind(.folder("primrose"), to: ConnectionBinding(projects: [primrose]))
        #expect(
            question
                == ConnectionBindQuestion(
                    target: .folder("primrose"),
                    binding: ConnectionBinding(projects: [primrose]),
                    names: ["primrose"],
                    count: 1,
                    users: [ConnectionBindQuestion.User(name: "Morning logs", project: "drakkar")]
                )
        )
        #expect(store.snapshot.bindings.folder("primrose") == own)

        await actions.performBind(.folder("primrose"), to: ConnectionBinding(projects: [primrose])).value
        #expect(store.snapshot.bindings.folder("primrose") == ConnectionBinding(projects: [primrose]))
        store.stop()
    }
}
