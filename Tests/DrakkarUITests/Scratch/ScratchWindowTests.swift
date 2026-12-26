import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// The Scratch window's title bar, bottom bar and menus at the sizes the user can give the window.
@MainActor
@Suite("Scratch window", .hangGuard)
struct ScratchWindowTests {
    private static let names = [
        "Compare JSON parsers", "shell", "Regex for dates", "Draft a letter", "Convert CSV to SQL",
    ]

    private func header(tabs count: Int, active: Int, width: CGFloat) -> (header: ScratchWindowHeader, ids: [UUID]) {
        let header = ScratchWindowHeader()
        let faces = Self.names.prefix(count).map { name in
            var face = TabFace(id: UUID(), mark: name == "shell" ? .shell : .agent(.claude), name: name)
            face.dot = .working
            return face
        }
        header.tabs.show(faces, activeID: faces.indices.contains(active) ? faces[active].id : nil)
        header.frame = NSRect(x: 0, y: 0, width: width, height: ScratchWindowMetrics.headerHeight)
        header.layoutSubtreeIfNeeded()
        // The first pass scrolls the tab in front into sight.
        header.tabs.layoutSubtreeIfNeeded()
        return (header, faces.map(\.id))
    }

    @Test("The title bar is as high as a project's row of tabs")
    func headerHeight() {
        #expect(ScratchWindowMetrics.headerHeight == Metrics.tabStripHeight)
    }

    @Test(
        "In the smallest window the tab in front is whole, and 28 points stay free to drag the window by",
        arguments: 0..<5
    )
    func smallestWindow(active: Int) throws {
        let width = ScratchWindowFrame.minimumSize.width
        let (header, ids) = header(tabs: 5, active: active, width: width)
        let button = try #require(header.tabs.button(of: ids[active]))
        let shown = header.tabs.scroller.convert(header.tabs.scroller.bounds, to: header)
        let frame = button.convert(button.bounds, to: header)
        #expect(frame.minX >= shown.minX - 0.5 && frame.maxX <= shown.maxX + 0.5)
        let plus = header.tabs.newButton
        #expect(!plus.isHidden)
        let end = plus.convert(plus.bounds, to: header).maxX
        #expect(header.history.frame.minX - end >= 28)
        #expect(shown.minX >= ScratchWindowMetrics.headerLeft)
    }

    @Test("A press on the free space reaches the title bar, which drags the window, in another window's focus too")
    func freeSpaceDrags() {
        let (header, _) = header(tabs: 2, active: 0, width: 760)
        let free = NSPoint(x: header.history.frame.minX - 10, y: header.bounds.midY)
        #expect(header.hitTest(free) === header)
        #expect(header.acceptsFirstMouse(for: nil))
        #expect(header.history.acceptsFirstMouse(for: nil))
        #expect(header.tabs.newButton.acceptsFirstMouse(for: nil))
    }

    @Test("+ without servers is two rows without a header, ↵ on the agent")
    func newTabMenuWithoutServers() {
        let section = NewTabSection(place: "", icon: .folder, isHere: true, agents: [.claude]) { _ in }
        let entries = NewTabMenu.entries([section], order: [])
        let items = entries.compactMap { entry in if case .item(let item) = entry { item } else { nil } }
        #expect(items.count == entries.count)
        #expect(items.map(\.title) == ["Claude", "Shell"])
        #expect(items.map(\.key) == ["1", "2"])
        #expect(items.map(\.isReturnDefault) == [true, false])
    }

    @Test("The history names the server of a session, greys one out of reach, and says when there is none")
    func historyMenu() throws {
        let row = ScratchHistoryRow(id: "s-1", title: "Clean old docker images", date: Date())
        let away = ScratchHistoryRow(id: "s-2", title: "Nginx config check", date: Date())
        let here = ScratchHistoryRow(id: "s-3", title: "Cron syntax", date: Date())
        let entries = ScratchHistoryMenu.entries(
            rows: [row, away, here],
            now: Date(),
            calendar: .current,
            server: { row in
                switch row.id {
                case "s-1": MachineSummary(name: "dev-1", address: "me@dev-1")
                case "s-2": MachineSummary(name: "hardbox", address: "me@hardbox", health: .offline(since: "14:02"))
                default: nil
                }
            },
            pick: { _ in }
        )
        let items = entries.compactMap { entry in if case .item(let item) = entry { item } else { nil } }
        #expect(items.map(\.tag) == ["dev-1", "hardbox", nil])
        #expect(items.map(\.isEnabled) == [true, false, true])

        let empty = ScratchHistoryMenu.entries(
            rows: [],
            now: Date(),
            calendar: .current,
            server: { _ in nil },
            pick: { _ in }
        )
        guard case .item(let none)? = empty.last else {
            Issue.record("No row")
            return
        }
        #expect(none.title == "No earlier sessions")
        #expect(!none.isEnabled)
    }

    @Test("The bottom bar cuts the folder and folds the usage, whose share of the context stays in the smallest window")
    func bottomBar() throws {
        let bar = ScratchStatusBar()
        let folder = "~/Library/Application Support/Drakkar/scratch"
        bar.show(ScratchStatusBar.Content(folder: folder, shell: "zsh"))
        bar.frame = NSRect(x: 0, y: 0, width: 760, height: Metrics.statusBarHeight)
        bar.layoutSubtreeIfNeeded()
        func shown() -> [String] {
            bar.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
        }
        #expect(shown() == [folder, "zsh"])

        var usage = AgentUsage()
        usage.model = "Opus 5.6"
        usage.effort = "high"
        usage.context = AgentUsage.Context(usedTokens: 220_000, windowSize: 1_000_000, percent: 22)
        bar.show(ScratchStatusBar.Content(folder: folder, usage: (usage, StatusBarParts())))
        bar.layoutSubtreeIfNeeded()
        #expect(shown() == [folder, "Opus 5.6 · high · 22% of 1M"])
        bar.frame.size.width = 200
        bar.needsLayout = true
        bar.layoutSubtreeIfNeeded()
        #expect(shown().last?.contains("22%") == true)

        bar.show(ScratchStatusBar.Content(folder: folder, shell: "zsh"))
        bar.needsLayout = true
        bar.layoutSubtreeIfNeeded()
        #expect(shown().last == "zsh")
        #expect(shown().first != folder)
    }
}
