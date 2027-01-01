import AppKit
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Synchronization
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Sessions list")
struct SessionListViewTests {
    private static let noActions = SessionRowActions(
        view: { _ in },
        goToTab: { _ in },
        continueSession: { _ in },
        fork: { _ in },
        beginRename: { _ in },
        rename: { _, _ in },
        cancelRename: {},
        select: { _ in },
        open: { _ in },
        toggleFavourite: { _ in },
        mainName: { "main" }
    )

    private func groups(_ count: Int) -> [SessionGroup] {
        let rows = (0..<count).map { index in
            SessionRow(
                summary: SessionSummary(
                    id: "s\(index)",
                    agent: .claude,
                    cwd: URL(filePath: "/p/shop", directoryHint: .isDirectory),
                    title: "Session \(index)",
                    titleSource: .generated,
                    branch: "main",
                    messageCount: 4,
                    startedAt: nil,
                    updatedAt: .now,
                    isHeadless: false,
                    transcript: URL(filePath: "/t/s\(index).jsonl")
                ),
                place: .main,
                liveness: .ended,
                when: "now"
            )
        }
        return [SessionGroup(day: .today, rows: rows)]
    }

    @Test("The rows keep the list's whole width, whether they scroll or not, and their text stays off the scroller")
    func rowsKeepTheirWidth() throws {
        let list = SessionListView(actions: Self.noActions)
        list.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
        let scroll = try #require(list.subviews.lazy.compactMap { $0 as? NSScrollView }.first)
        list.layoutSubtreeIfNeeded()
        let canvas = try #require(scroll.documentView)

        list.show(groups(60), selectedID: nil, renamingID: nil, query: "")
        list.layoutSubtreeIfNeeded()
        #expect(canvas.frame.height > scroll.frame.height)
        #expect(canvas.frame.width == scroll.frame.width)
        #expect(SessionListMetrics.listSide + SessionListMetrics.rowPadding >= ScrollerMetrics.strip)

        list.show(groups(1), selectedID: nil, renamingID: nil, query: "")
        list.layoutSubtreeIfNeeded()
        #expect(canvas.frame.width == scroll.frame.width)
    }

    @Test("A selection revealed before the list has a size comes into view once it has one")
    func revealsOnceLaidOut() throws {
        for (selected, scrolls) in [("s0", false), ("s40", true)] {
            let list = SessionListView(actions: Self.noActions)
            let scroll = try #require(findScroll(in: list))
            list.show(groups(60), selectedID: selected, renamingID: nil, query: "")
            list.revealSelection()
            list.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
            list.layoutSubtreeIfNeeded()
            #expect((scroll.contentView.bounds.minY > 0) == scrolls)
        }
    }

    @Test("A session asked for comes into view, and again after the reader scrolled away from it")
    func askedSessionComesIntoView() async throws {
        // Sessions held in memory: transcripts on disk take a hop through the shared executors for
        // each file, which a parallel run under load makes slow; the list needs only enough rows.
        let sessions = HeldSessions()
        let project = try BenchProject(name: "shop", sessions: sessions)
        defer { project.remove() }
        try await project.fill(commits: 1, local: 0, remote: 0, tags: 0)
        sessions.held = (0..<60).map { index in
            SessionSummary(
                id: "s\(index)",
                agent: .claude,
                cwd: project.root,
                title: "Session \(index)",
                titleSource: .generated,
                branch: "main",
                messageCount: 2,
                startedAt: nil,
                updatedAt: .now.addingTimeInterval(-Double(index) * 1800),
                isHeadless: false,
                transcript: URL(filePath: "/t/s\(index).jsonl")
            )
        }
        let host = FlippedView()
        let window = Bench.window(with: host, size: NSSize(width: 1000, height: 600))
        let store = SessionsStore(project: project.store)
        let screen = SessionListScreen(store: store, project: project.store)
        host.addSubview(screen)
        screen.frame = host.bounds
        store.resume()
        defer { store.pause() }
        #expect(await eventually { store.listed?.searched == 60 })
        // Far below the 600-point window.
        let id = try #require(store.listed?.rows[40].id)
        let scroll = try #require(findScroll(in: screen))
        func offset() -> CGFloat {
            Bench.settle(window)
            return scroll.contentView.bounds.minY
        }
        #expect(offset() == 0)

        project.store.viewState.showSession(id)
        #expect(await eventually { store.selectedID == id && offset() > 0 })
        let revealed = offset()

        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(offset() == 0)
        project.store.viewState.showSession(id)
        #expect(await eventually { offset() == revealed })
        withExtendedLifetime(window) {}
    }

    private func findScroll(in view: NSView) -> NSScrollView? {
        for subview in view.subviews {
            if let scroll = subview as? NSScrollView { return scroll }
            if let scroll = findScroll(in: subview) { return scroll }
        }
        return nil
    }
}

/// The sessions of a project as one list held in memory, with no transcripts, registry or watching.
private final class HeldSessions: SessionStore, Sendable {
    private let list = Mutex<[SessionSummary]>([])

    var held: [SessionSummary] {
        get { list.withLock { $0 } }
        set { list.withLock { $0 = newValue } }
    }

    func sessions(in scope: SessionScope) async -> [SessionSummary] { held }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        let current = held
        return AsyncStream { $0.yield(current) }
    }

    func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] { [] }

    func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        AsyncThrowingStream { $0.yield([]) }
    }

    func liveSessions() async -> [AgentPresence] { [] }

    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        AsyncStream { $0.yield([]) }
    }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {}

    func hasTranscript(ofSession sessionID: String) async -> Bool? {
        held.contains { $0.id == sessionID }
    }
}
