import AppKit
import DrakkarCore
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
}
