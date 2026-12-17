import AppKit
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Git log: a commit row opens in Review")
struct GitLogOpenInReviewTests {
    private let commits = ["a41c9e2f00", "fcaf6390aa"].map { hash in
        Commit(hash: hash, parents: ["p"], author: "Novak.J", email: "", date: Date(), subject: "subject \(hash)")
    }

    /// The table in a window, showing ``commits`` with `selected`, and what it reported.
    private final class Probe {
        let table = GitLogTable()
        let window: NSWindow
        var selected: [String] = []
        var opened: [String] = []
        var menus: [String] = []
        /// Where in the window each menu was asked for.
        var menuPoints: [NSPoint] = []

        init(_ commits: [Commit], selected shown: Commit?) {
            table.show(commits: commits, graph: [], remotes: [], selected: shown)
            table.frame = NSRect(origin: .zero, size: table.frame.size)
            window = OffscreenWindow(size: table.frame.size, styleMask: [])
            window.contentView?.addSubview(table)
            table.onSelect = { [unowned self] in selected.append($0.hash) }
            table.onOpen = { [unowned self] in opened.append($0.hash) }
            table.onMenu = { [unowned self] commit, point in
                menus.append(commit.hash)
                menuPoints.append(point)
            }
        }

        /// A mouse event on the second row.
        func mouse(_ type: NSEvent.EventType, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let point = table.convert(NSPoint(x: 10, y: LogTableMetrics.row * 1.5), to: nil)
            return try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: flags,
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: clicks,
                    pressure: 1
                )
            )
        }
    }

    @Test("A click selects the row; a double-click also opens it in Review")
    func doubleClickOpens() throws {
        let probe = Probe(commits, selected: nil)
        probe.table.mouseDown(with: try probe.mouse(.leftMouseDown))
        #expect(probe.selected == [commits[1].hash])
        #expect(probe.opened.isEmpty)
        probe.table.mouseDown(with: try probe.mouse(.leftMouseDown, clicks: 2))
        #expect(probe.opened == [commits[1].hash])
        #expect(probe.menus.isEmpty)
    }

    @Test("A right click and a ⌃-click select the row and open its menu where the click was")
    func rightClickMenu() throws {
        let probe = Probe(commits, selected: nil)
        let right = try probe.mouse(.rightMouseDown)
        let control = try probe.mouse(.leftMouseDown, flags: .control)
        probe.table.rightMouseDown(with: right)
        probe.table.mouseDown(with: control)
        #expect(probe.menus == [commits[1].hash, commits[1].hash])
        #expect(probe.menuPoints == [right.locationInWindow, control.locationInWindow])
        #expect(probe.selected == [commits[1].hash, commits[1].hash])
        #expect(probe.opened.isEmpty)
    }

    @Test("↵ opens the selected commit in Review")
    func returnOpens() throws {
        let probe = Probe(commits, selected: commits[0])
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: probe.window.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )
        probe.table.keyDown(with: key)
        #expect(probe.opened == [commits[0].hash])
    }

    @Test("The row's menu: COMMIT with the short hash, Open in Review with ↵, Copy hash")
    func menu() {
        var opened = 0
        var copied = 0
        let entries = GitLogPanel.menuEntries(of: commits[0], open: { opened += 1 }, copyHash: { copied += 1 })
        guard case .header(let title, _, _, _, let trailing) = entries.first else {
            Issue.record("expected the COMMIT header first")
            return
        }
        #expect(title == "COMMIT" && trailing == "a41c9e2")
        let items = entries.compactMap { entry -> MenuItem? in
            guard case .item(let item) = entry else { return nil }
            return item
        }
        #expect(items.map(\.title) == ["Open in Review", "Copy hash"])
        #expect(items.map(\.key) == ["↵", nil])
        #expect(items.map(\.icon) == [.review, .copy])
        items.forEach { $0.action?() }
        #expect(opened == 1 && copied == 1)
    }

    @Test("The commit chip shows the short hash, and the note of a merge or a first commit; the tooltip the rest")
    func chipWords() {
        let base = commits[0]
        var merge = base
        merge.parents = ["c5e21aa000", "2"]
        var root = base
        root.parents = []
        let chip = ReviewCommitChip()
        func words() -> [String] {
            chip.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
        }
        chip.show(base)
        #expect(words() == ["a41c9e2"])
        let tip = chip.toolTip?.components(separatedBy: "\n") ?? []
        #expect(tip.count == 2 && tip.first == base.subject && tip.last?.hasPrefix("Novak.J · ") == true)
        chip.show(merge)
        #expect(words() == ["a41c9e2", "· vs first parent"])
        chip.show(root)
        #expect(words() == ["a41c9e2", "· root commit"])
    }
}
