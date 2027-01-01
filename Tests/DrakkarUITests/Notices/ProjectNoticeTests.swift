import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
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
        app = AppStore(
            services: benches[0].store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        window = WindowModel()
        window.projects = benches.map(\.store)
        app.appWindows.windows = [window]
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
    @Test("What the user removed has a grey dot and its Undo; what an agent did or went in part stands out")
    func removalByUser() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let task = BacklogTask(number: 1, title: "Old task", createdAt: Date())
        let tasks = try #require(fixture.post(.tasksDeleted([BacklogNotice.Item(task: task, index: 0)])))
        #expect(fixture.presenter.face(of: tasks).mark == .dot(.quiet))
        #expect(fixture.links(of: tasks) == ["Undo"])
        for (byAgent, dot) in [(false, DotStyle.quiet), (true, .done)] {
            let told = AutomationNotice.connectionDeleted(name: "db", stopped: [], byAgent: byAgent)
            let connection = try #require(fixture.post(.automation(told)))
            #expect(fixture.presenter.face(of: connection).mark == .dot(dot))
        }
        let undo = DeleteUndo(batch: UUID(), name: "ws-3")
        for (isPartial, dot) in [(false, DotStyle.quiet), (true, .waiting)] {
            let told = ProjectNotice.removedCopies(title: "Deleted 2", detail: nil, isPartial: isPartial, undo: undo)
            let copies = try #require(fixture.post(.project(told)))
            #expect(fixture.presenter.face(of: copies).mark == .dot(dot))
        }
        let merged = ProjectNotice.removedMerged(title: "ws-3 merged", into: "main", undo: undo)
        #expect(fixture.presenter.face(of: try #require(fixture.post(.project(merged)))).mark == .dot(.done))
        let kinds: [(DeletedKind, DotStyle)] = [
            (.byUser, .quiet), (.byAgent, .done), (.partial, .waiting), (.teardownFailed, .waiting),
            (.notRestored, .error),
        ]
        for (kind, dot) in kinds {
            let deleted = ReviewNotice.deleted(
                title: "ws-3 deleted",
                detail: "",
                kind: kind,
                output: nil,
                undo: nil
            )
            let notice = try #require(fixture.post(.review(deleted)))
            #expect(fixture.presenter.face(of: notice).mark == .dot(dot))
        }
    }

    @Test("An agent at the usage limit: a grey dot, `Claude hit the usage limit` and when it resets, if known")
    func usageLimit() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        func face(_ body: String) throws -> NoticeFace {
            let state = AgentStateNotice(kind: .limit, agent: .claude, place: "drakkar · main", body: body)
            return fixture.presenter.face(of: try #require(fixture.post(.agent(state))))
        }
        let timed = try face("Usage limit · resets at 20:20")
        #expect(timed.mark == .dot(.limit))
        #expect(timed.title == "Claude hit the usage limit")
        #expect(timed.text == "resets at 20:20")
        let untimed = try face("Usage limit")
        #expect(untimed.title == "Claude hit the usage limit")
        #expect(untimed.text == nil)
    }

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

    @Test("A rename's outcome says where it comes from, what moved, why a server had no part and what failed")
    func fileRenameOutcome() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outcome = FileRenameOutcome(
            tone: .error,
            title: "Updated 5 references in 2 files, 1 file failed",
            text: "conn.py → link.py",
            note: "pyright did not answer in 5 s",
            alert: "tests/test_conn.py: changed on disk"
        )
        let notice = try #require(fixture.post(.project(.fileRename(outcome))))
        let face = fixture.presenter.face(of: notice)
        #expect(face.mark == .dot(.error))
        #expect(face.title == outcome.title)
        #expect(face.project == "drakkar")
        #expect(face.tab == "Files")
        #expect(face.text == "conn.py → link.py\npyright did not answer in 5 s")
        #expect(face.alert == "tests/test_conn.py: changed on disk")
        let waiting = FileRenameOutcome(tone: .waiting, title: "Renamed conn.py", text: "conn.py → link.py")
        let yellow = try #require(fixture.post(.project(.fileRename(waiting))))
        #expect(fixture.presenter.face(of: yellow).mark == .dot(.waiting))
        #expect(yellow.lifetime == .standard)
        let done = FileRenameOutcome(tone: .done, title: "Updated 1 reference in 1 file", text: "conn.py → link.py")
        #expect(try #require(fixture.post(.project(.fileRename(done)))).lifetime == .reply)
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
        fixture.app.appWindows.windowToFocus = nil
        notice.mouseDown(with: event)
        #expect(fixture.window.selectedProject === fixture.drakkar)
        #expect(fixture.app.appWindows.windowToFocus == nil)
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
                .review(.deleted(title: "ws-3 deleted", detail: "", kind: .teardownFailed, output: output, undo: gone))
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
                .review(.deleted(title: "ws-3 deleted", detail: "", kind: .teardownFailed, output: output, undo: nil))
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
        let finished = NoticeContent.agent(
            AgentStateNotice(kind: .finished, agent: .claude, place: "drakkar · main", body: "Finished")
        )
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
            AgentStateNotice(kind: .needsYou, agent: .claude, place: "drakkar · main", body: ask.line, ask: ask)
        )
        let notice = try #require(fixture.post(content, tab: UUID()))
        let face = fixture.presenter.face(of: notice)
        #expect(face.title == "Claude asks to run")
        #expect(face.text == "swift test --filter Notice" && face.textIsCode)
        #expect(face.project == "drakkar")
        if case .dot(.waiting) = face.mark {} else { Issue.record("expected the yellow dot, got \(face.mark)") }
    }

    @Test("A renamed branch says its new name in the title and the old one with where it went in the text")
    func renamedBranchWords() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let notice = try #require(fixture.post(.branchRenamed(Self.renamed(.renamed))))
        let face = fixture.presenter.face(of: notice)
        #expect(face.title == "Renamed to feature/b")
        #expect(face.text == "Was feature/a · here and on origin")
        #expect(face.alert == nil)
        #expect(face.links.isEmpty)
        if case .dot(.done) = face.mark {} else { Issue.record("expected the green dot, got \(face.mark)") }
    }

    @Test("A rename origin refused is yellow with git's answer and Retry on origin, from the stack and the history")
    func renamedBranchRetry() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hooks = WindowHooks()
        var retried: [BranchRenameRetry] = []
        var parts = WindowParts.none
        parts.git = RetrySpy { retry in
            retried.append(retry)
            return true
        }
        hooks.install(parts)
        let presenter = NoticePresenter(store: fixture.app, hooks: hooks, window: nil)
        let result = Self.renamed(.failed(message: "Permission to drakkar.git denied.", pushed: false))
        let notice = try #require(fixture.post(.branchRenamed(result)))
        let face = presenter.face(of: notice)
        #expect(face.title == "Renamed to feature/b here only")
        #expect(face.text == "Was feature/a · origin still has feature/a")
        #expect(face.alert == "Permission to drakkar.git denied.")
        if case .dot(.waiting) = face.mark {} else { Issue.record("expected the yellow dot, got \(face.mark)") }
        #expect(face.actions.map(\.title) == ["Retry on origin"])
        try #require(face.actions.first).run()
        #expect(await eventually { retried == [result.retry] })
        let row = try #require(fixture.post(.branchRenamed(result), inStack: false))
        let links = presenter.face(of: row, inHistory: true).links.compactMap { item -> String? in
            guard case .link(let action, let left) = item else { return nil }
            return "\(action.title) \(left ?? "")"
        }
        #expect(links.count == 1)
        #expect(links.first?.wholeMatch(of: /Retry on origin [12]:\d\d/) != nil)
    }

    @Test(
        "Retry on origin reads Retrying… and does nothing while it runs; gone once it went through, back once it failed",
        arguments: [true, false]
    )
    func renamedBranchRetrying(wentThrough: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let hooks = WindowHooks()
        let gate = RetryGate()
        var parts = WindowParts.none
        parts.git = RetrySpy { _ in await gate.wait() }
        hooks.install(parts)
        let presenter = NoticePresenter(store: fixture.app, hooks: hooks, window: nil)
        let result = Self.renamed(.failed(message: "Permission to drakkar.git denied.", pushed: false))
        let notice = try #require(fixture.post(.branchRenamed(result)))
        let links = { (inHistory: Bool) -> [String] in
            guard let shown = fixture.center.notice(notice.id) else { return [] }
            return presenter.face(of: shown, inHistory: inHistory).links.map { item in
                switch item {
                case .link(let action, _): action.title
                case .note(let words): "(\(words))"
                }
            }
        }
        try #require(presenter.face(of: notice).actions.first).run()
        #expect(links(true) == ["(Retrying…)"])
        let row = try #require(fixture.center.notice(notice.id))
        #expect(presenter.face(of: row, inHistory: true).actions.isEmpty)
        #expect(await eventually { gate.isWaiting })
        gate.finish(wentThrough)
        #expect(await eventually { fixture.center.notice(notice.id)?.actionWork != .running })
        #expect(links(true) == (wentThrough ? [] : ["Retry on origin"]))
    }

    @Test("An Inbox Delete's Undo the store refuses tells why")
    func refusedInboxUndo() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let deletion = InboxDeletion(item: UUID(), title: "Logs", list: .inbox, wasSelected: false, queuePlace: nil)
        // On its way to the Trash: Undo is offered, and with no Inbox folder here the store refuses it.
        fixture.app.inbox.trashedItems[deletion.item] = .some(nil)
        let notice = try #require(fixture.post(.automation(.inboxDeleted(deletion))))
        try fixture.run("Undo", of: notice)
        let told = await eventually {
            fixture.center.history.contains { row in
                guard case .message(let message) = row.content else { return false }
                return message.title == "Logs not restored" && message.tone == .error && message.detail != nil
            }
        }
        #expect(told)
    }

    @Test("A connection binding's Undo the store refuses tells why, not only Undone")
    func refusedBindingUndo() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let change = ConnectionBindingChange(
            target: .folder("work"),
            binding: ConnectionBinding(projects: ["/p"]),
            names: ["p"],
            was: ConnectionBinding(),
            stopped: []
        )
        // With no connections file here the store refuses the Undo.
        let notice = try #require(fixture.post(.automation(.bound(change))))
        try fixture.run("Undo", of: notice)
        let told = await eventually {
            fixture.center.history.contains { row in
                guard case .message(let message) = row.content else { return false }
                return message.title == "work not restored" && message.tone == .error && message.detail != nil
            }
        }
        #expect(told)
    }

    @Test("A downloaded update: its first change and +N more, Restart now, What's new, installs on quit in the history")
    func readyUpdate() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let ready = try #require(fixture.post(.update(UpdateNotice(.ready, offer: Self.offer))))
        let face = fixture.presenter.face(of: ready)
        #expect(face.title == "Drakkar 0.2.0 is ready")
        #expect(face.text == "One")
        #expect(face.textMore == "+1 more")
        #expect(face.textLines == 1)
        #expect(fixture.links(of: ready) == ["Restart now", "What’s new", "(or it installs when you quit)"])
        let row = fixture.presenter.face(of: ready, inHistory: true)
        #expect(row.text == "Installs when you quit Drakkar")
        #expect(row.textMore == nil)
        #expect(fixture.links(of: ready, inHistory: true) == ["Restart now", "What’s new"])
    }

    @Test("A found update: Install… opens the update window; a failed background download: Retry")
    func availableAndFailedUpdate() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let updater = FakeUpdates()
        let updates = AppUpdates(updater: updater, currentVersion: "0.1.0", app: fixture.app)
        fixture.app.appNotices.updates = updates
        updates.start()
        let found = try #require(fixture.post(.update(UpdateNotice(.available, offer: Self.offer))))
        #expect(fixture.presenter.face(of: found).title == "Drakkar 0.2.0 is available")
        #expect(fixture.links(of: found) == ["Install…", "What’s new"])
        try fixture.run("Install…", of: found)
        #expect(updates.isWindowShown)
        let reason = "The download stopped: the connection was lost."
        let failed = try #require(
            fixture.post(.update(UpdateNotice(.downloadFailed(reason: reason), offer: Self.offer)))
        )
        let face = fixture.presenter.face(of: failed)
        #expect(face.title == "Could not download Drakkar 0.2.0")
        #expect(face.mark == .dot(.error))
        #expect(face.text == reason)
        #expect(fixture.links(of: failed) == ["Retry"])
    }

    @Test("A card says the words the banner says: the title, the command, the text and the red lines of NoticeWords")
    func cardSaysTheNoticesWords() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let failed = SetupFailedNotice(
            workspace: "fix-login",
            path: fixture.drakkar.project.root.appending(path: "fix-login"),
            host: HostID(rawValue: "mac"),
            command: "npm ci",
            code: 1,
            error: "npm ERR! ERESOLVE"
        )
        let contents: [NoticeContent] = [
            .project(.gitInitialized(branch: "main")),
            .project(.fetchFailed(lines: ["Couldn’t fetch origin: no route"])),
            .review(.pushed(remoteBranch: "fix", localBranch: "ws-2")),
            .review(.changedOnDisk(path: "a.swift")),
            .review(
                .merged(name: "ws-2", target: "main", commits: 2, files: 3, workspaceDeleted: true, stash: nil)
            ),
            .hookServer(.lost(agent: .claude)),
            .hookServer(.listeningAgain),
            .hookServer(.toolsUnreachable(agent: .claude, version: nil)),
            .setupFailed(failed),
            .command(FinishedCommand(command: "npm test", exitCode: 1, duration: .seconds(48))),
            .welcome("shop is gone"),
            .languageServer(.stopped(name: "gopls", reason: "It crashed 3 times")),
            .agent(
                AgentStateNotice(kind: .failed, agent: .claude, place: "drakkar · main", body: "Failed · server error")
            ),
            .machine(.away(AwaySummary(since: "12:03", events: 2, waiting: 1, machines: ["HardBox"]))),
            .message(NoticeMessage(.error, title: "Not saved", detail: "The disk is full", alert: "a.swift")),
        ]
        for content in contents {
            let notice = try #require(fixture.post(content))
            let face = fixture.presenter.face(of: notice)
            let shown = NoticeWords(face.title, face.text, code: face.code, alert: face.alert)
            var words = notice.words
            words.author = nil
            #expect(shown == words, "\(content)")
        }
    }

    private static let offer = UpdateOffer(
        version: "0.2.0",
        notes: ReleaseNotes(groups: [.init(heading: "Fixed", lines: ["One", "Two"])])
    )

    private static func renamed(_ origin: BranchRenameOrigin) -> BranchRenameResult {
        BranchRenameResult(
            oldName: "feature/a",
            newName: "feature/b",
            ends: [BranchRenameEnd(project: nil, origin: origin, originBranch: "feature/a")]
        )
    }

    private static func backlog(_ change: BacklogNotice.Change, root: URL) -> BacklogNotice {
        BacklogNotice(change: change, tabID: UUID(), projectRoot: root, place: "main", items: [], changedAt: .now)
    }
}

/// Git screens that only answer Retry on origin.
private final class RetrySpy: GitPerformer {
    private let retry: (BranchRenameRetry) async -> Bool

    init(_ retry: @escaping (BranchRenameRetry) async -> Bool) {
        self.retry = retry
    }

    func perform(_ action: GitAction) {}

    func branchMenu(_ project: ProjectStore, ref: BranchRef) -> PopupMenu {
        PopupMenu([], width: Metrics.rowMenuWidth)
    }

    func gitLogPanel(for project: ProjectStore) -> NSView { NSView() }

    func retryBranchRename(_ retry: BranchRenameRetry, in project: ProjectStore) async -> Bool {
        await self.retry(retry)
    }
}

/// Holds a Retry until the test lets it end.
@MainActor
private final class RetryGate {
    private var waiting: CheckedContinuation<Bool, Never>?

    var isWaiting: Bool { waiting != nil }

    func wait() async -> Bool {
        await withCheckedContinuation { waiting = $0 }
    }

    func finish(_ wentThrough: Bool) {
        waiting?.resume(returning: wentThrough)
        waiting = nil
    }
}

/// An updater that finds nothing and records nothing.
private final class FakeUpdates: AppUpdater {
    private(set) var onEvent: ((AppUpdaterEvent) -> Void)?
    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) { self.onEvent = onEvent }
    func setAutomatic(_ automatic: Bool) {}
    func check() {}
    func choose(_ choice: UpdateChoice) {}
    func cancel() {}
    func restart() {}
    func restartRefused() {}
}
