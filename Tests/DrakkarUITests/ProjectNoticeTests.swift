import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// The projects `drakkar` and `primrose`, each on its own folder, in one window of a fresh app store.
@MainActor
private struct Fixture {
    let benches: [BenchProject]
    let app: AppStore
    let window: WindowModel
    let presenter: NoticePresenter

    var drakkar: ProjectStore { benches[0].store }
    var primrose: ProjectStore { benches[1].store }
    var center: NoticeCenter { app.noticeCenter }

    init() throws {
        benches = [try BenchProject(name: "drakkar"), try BenchProject(name: "primrose")]
        app = AppStore(services: benches[0].store.services)
        window = WindowModel()
        window.projects = benches.map(\.store)
        app.windows = [window]
        presenter = NoticePresenter(
            store: app,
            hooks: WindowHooks(),
            window: OffscreenWindow(size: NSSize(width: 800, height: 600))
        )
    }

    func remove() { benches.forEach { $0.remove() } }

    /// Posts `content` from drakkar into the window's stack, or straight into the history.
    func post(_ content: NoticeContent, inStack: Bool = true, tab: UUID? = nil) -> Notice? {
        var source = drakkar.noticeSource
        source.tab = tab
        let id = center.post(content, category: nil, from: source, in: inStack ? .project(window.id) : nil)
        return center.notice(id)
    }

    func links(of notice: Notice, inHistory: Bool = false) -> [String] {
        presenter.face(of: notice, inHistory: inHistory).links.map { item in
            switch item {
            case .link(let action, let left): left.map { "\(action.title) \($0)" } ?? action.title
            case .note(let words): "(\(words))"
            }
        }
    }

    func run(_ title: String, of notice: Notice, inHistory: Bool = false) throws {
        let action = try #require(presenter.face(of: notice, inHistory: inHistory).actions.first { $0.title == title })
        action.run()
    }
}

@MainActor
@Suite("A project's notice in a window of several projects")
struct ProjectNoticeTests {
    @Test("The notice names its project on its second line, whichever project is in front")
    func namesProject() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        fixture.window.selectedProjectID = fixture.primrose.id
        let notice = try #require(fixture.post(.project(.done(title: "ws merged into main · removed", detail: ""))))
        let face = fixture.presenter.face(of: notice)
        #expect(face.project == "drakkar")
        #expect(face.title == "ws merged into main · removed")
    }

    @Test("A click on the notice's text shows its project again; on its own project it changes nothing")
    func clickSelectsProject() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        fixture.window.selectedProjectID = fixture.primrose.id
        let posted = try #require(fixture.post(.project(.done(title: "ws merged into main · removed", detail: ""))))
        let notice = NoticeView(fixture.presenter.face(of: posted))
        let width = Metrics.noticeWidth
        notice.frame = NSRect(x: 0, y: 0, width: width, height: notice.fittingHeight(width: width))
        notice.layout()
        let labels = notice.subviews.compactMap { $0 as? TextLabel }
        let title = try #require(labels.first { $0.stringValue.hasPrefix("ws merged") })
        let point = NSPoint(x: title.frame.midX, y: title.frame.midY)
        #expect(notice.hitTest(point) === notice)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        notice.mouseDown(with: event)
        #expect(fixture.window.selectedProject === fixture.drakkar)
        fixture.app.windowToFocus = nil
        notice.mouseDown(with: event)
        #expect(fixture.window.selectedProject === fixture.drakkar)
        #expect(fixture.app.windowToFocus == nil)
    }
}

@MainActor
@Suite("Notice presenter")
struct NoticePresenterTests {
    @Test("Links that lead somewhere outlive an Undo whose workspace left the trash; the Undo goes")
    func openLinksOutliveUndo() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let gone = DeleteUndo(batch: UUID(), name: "ws-3")
        let merged = try #require(
            fixture.post(
                .review(
                    .merged(
                        name: "ws-3",
                        target: "main",
                        commits: 2,
                        files: 3,
                        workspaceDeleted: true,
                        stash: nil,
                        undo: gone
                    )
                )
            )
        )
        #expect(!fixture.center.actionsLive(merged))
        #expect(fixture.links(of: merged) == ["View in Git log"])
        let output = TeardownOutput(workspace: "ws-3", text: "docker compose down: exit 1")
        let deleted = try #require(
            fixture.post(
                .review(.deleted(title: "ws-3 deleted", detail: "", teardownFailed: true, output: output, undo: gone))
            )
        )
        #expect(fixture.links(of: deleted) == ["Show full output"])
    }

    @Test("Show full output keeps its notice on screen; Show closes its own")
    func keepsOrCloses() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let output = TeardownOutput(workspace: "ws-3", text: "docker compose down: exit 1")
        let deleted = try #require(
            fixture.post(
                .review(.deleted(title: "ws-3 deleted", detail: "", teardownFailed: true, output: output, undo: nil))
            )
        )
        try fixture.run("Show full output", of: deleted)
        #expect(fixture.center.stack(in: .project(fixture.window.id)).contains { $0.id == deleted.id })
        let added = try #require(fixture.post(.backlog(Self.backlog(.added, root: fixture.drakkar.project.root))))
        try fixture.run("Show", of: added)
        #expect(!fixture.center.stack(in: .project(fixture.window.id)).contains { $0.id == added.id })
    }

    @Test("A history row's Undo shows the time it has left, and Undone once it ran")
    func historyUndo() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let changes = Self.backlog(.deleted, root: fixture.drakkar.project.root)
        let row = try #require(fixture.post(.backlog(changes), inStack: false))
        let links = fixture.links(of: row, inHistory: true)
        #expect(links.count == 1)
        #expect(links.first?.wholeMatch(of: /Undo [12]:\d\d/) != nil)
        try fixture.run("Undo", of: row, inHistory: true)
        let undone = try #require(fixture.center.notice(row.id))
        #expect(fixture.links(of: undone, inHistory: true) == ["(Undone)"])
    }

    @Test("Go to tab works from the stack, and from the history only while the tab is still there")
    func goToTabWhileTabIsThere() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let finished = NoticeContent.agent(AgentStateNotice(kind: .finished, place: "drakkar · main", body: "Finished"))
        let shown = try #require(fixture.post(finished, tab: UUID()))
        #expect(fixture.links(of: shown) == ["Go to tab"])
        let row = try #require(fixture.post(finished, inStack: false, tab: UUID()))
        #expect(fixture.links(of: row, inHistory: true).isEmpty)
    }

    @Test("An agent's notice says what happened in its title and where on its second line")
    func agentWords() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let ask = AgentAsk(verb: .run, subject: "swift test --filter Notice")
        let content = NoticeContent.agent(
            AgentStateNotice(kind: .needsYou, place: "drakkar · main", body: ask.line, ask: ask)
        )
        let notice = try #require(fixture.post(content, tab: UUID()))
        let face = fixture.presenter.face(of: notice)
        #expect(face.title == "claude asks to run")
        #expect(face.text == "swift test --filter Notice" && face.textIsCode)
        #expect(face.project == "drakkar")
        if case .dot(.waiting) = face.mark {} else { Issue.record("expected the yellow dot, got \(face.mark)") }
    }

    private static func backlog(_ change: BacklogNotice.Change, root: URL) -> BacklogNotice {
        BacklogNotice(change: change, tabID: UUID(), projectRoot: root, place: "main", items: [], changedAt: .now)
    }
}
