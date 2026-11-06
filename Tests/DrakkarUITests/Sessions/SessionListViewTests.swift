import AppKit
import DrakkarCore
import DrakkarServices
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
        mainName: { "main" },
        renameNote: { "" }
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

    @Test("A session asked for comes into view, and again after the reader scrolled away from it")
    func askedSessionComesIntoView() async throws {
        // Sessions held in memory: transcripts on disk take a hop through the shared executors for
        // each file, which a parallel run under load makes slow; the list needs only enough rows.
        let sessions = HeldSessions()
        let project = try BenchProject(name: "shop", sessions: sessions)
        defer { project.remove() }
        try project.fill(commits: 1, local: 0, remote: 0, tags: 0)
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
        let screen = SessionListScreen(store: store)
        host.addSubview(screen)
        screen.frame = host.bounds
        store.resume()
        defer { store.pause() }
        #expect(await eventually { store.listed?.total == 60 })
        // Far below the 600-point window.
        let id = try #require(store.listed?.rows[40].id)
        let scroll = try #require(findScroll(in: screen))
        func offset() -> CGFloat {
            Bench.settle(window)
            return scroll.contentView.bounds.minY
        }
        #expect(offset() == 0)

        project.store.showSession(id)
        #expect(await eventually { store.selectedID == id && offset() > 0 })
        let revealed = offset()

        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(offset() == 0)
        project.store.showSession(id)
        #expect(await eventually { offset() == revealed })
        withExtendedLifetime(window) {}
    }

    /// Tells whether `condition` comes to hold within `looks` looks, 5 ms apart.
    ///
    /// The limit counts looks, not time: in a parallel run other tests hold the main actor for
    /// seconds at a time, and a deadline runs out while this test does not get to look at all.
    private func eventually(looks: Int = 6000, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<looks {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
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

    let renameNote = ""

    var held: [SessionSummary] {
        get { list.withLock { $0 } }
        set { list.withLock { $0 = newValue } }
    }

    func copyFolders(inProject root: URL) -> [URL] { [] }

    func sessions(in scope: SessionScope) async -> [SessionSummary] { held }

    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        let current = held
        return AsyncStream { $0.yield(current) }
    }

    func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem] { [] }

    func followTranscript(at file: URL) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        AsyncThrowingStream { $0.yield([]) }
    }

    func liveSessions() async -> [AgentPresence] { [] }

    func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        AsyncStream { $0.yield([]) }
    }

    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {}

    func hasTranscript(ofSession sessionID: String) async -> Bool {
        held.contains { $0.id == sessionID }
    }
}
