import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Return and digit keys in a menu")
struct PopupReturnTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }()

    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    private func show(_ entries: [MenuEntry]) -> PopupMenu {
        let menu = PopupMenu(entries, width: 260)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        return menu
    }

    /// The rows of the "+" and split menus, as the strip builds them.
    private func agentMenu(_ picked: @escaping (AgentKind) -> Void) -> PopupMenu {
        show(TabStripView.agentRows(shellHint: "", claudeHint: "", pick: picked))
    }

    private static func rows(of menu: PopupMenu) -> [MenuRowView] {
        func subtree(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(subtree) }
        return subtree(menu).compactMap { $0 as? MenuRowView }
    }

    @Test("The strip's rows: Claude on 1 above Shell on 2, neither lit")
    func agentRowOrder() throws {
        let items = TabStripView.agentRows(shellHint: "", claudeHint: "") { _ in }
            .compactMap { entry -> MenuItem? in
                if case .item(let item) = entry { item } else { nil }
            }
        #expect(items.map(\.title) == ["Claude", "Shell"])
        #expect(items.map(\.accessKey) == ["1", "2"])
        #expect(items.map(\.isSelected) == [false, false])
    }

    @Test("The menu opens with no row lit, and ↵ right away opens a shell")
    func opensUnlitReturnOpensShell() throws {
        var picked: [AgentKind] = []
        let menu = agentMenu { picked.append($0) }
        #expect(Self.rows(of: menu).map(\.isLit) == [false, false])
        menu.keyDown(with: try key(36, "\r"))
        #expect(picked == [.shell])
    }

    @Test("The first ↓ highlights Shell, the row ↵ picks; the next one Claude")
    func arrowStartsAtReturnDefault() throws {
        var picked: [AgentKind] = []
        let first = agentMenu { picked.append($0) }
        first.keyDown(with: try key(125, ""))
        #expect(Self.rows(of: first).map(\.isLit) == [false, true])
        first.keyDown(with: try key(36, "\r"))
        let second = agentMenu { picked.append($0) }
        second.keyDown(with: try key(125, ""))
        second.keyDown(with: try key(125, ""))
        second.keyDown(with: try key(36, "\r"))
        #expect(picked == [.shell, .claude])
    }

    @Test("A menu with nothing lit: the first ↓ highlights its first row")
    func arrowStartsAtFirstRow() throws {
        var picked: [String] = []
        let menu = show([
            .header("PANE"), .item(MenuItem("Right") { picked.append("right") }),
            .item(MenuItem("Down") { picked.append("down") }),
        ])
        #expect(Self.rows(of: menu).map(\.isLit) == [false, false])
        menu.keyDown(with: try key(125, ""))
        #expect(Self.rows(of: menu).map(\.isLit) == [true, false])
        menu.keyDown(with: try key(36, "\r"))
        #expect(picked == ["right"])
    }

    @Test("1 opens claude and 2 a shell")
    func digitsPick() throws {
        var picked: [AgentKind] = []
        agentMenu { picked.append($0) }.keyDown(with: try key(18, "1"))
        agentMenu { picked.append($0) }.keyDown(with: try key(19, "2"))
        #expect(picked == [.claude, .shell])
    }

    @Test("A menu without a return default: ↵ picks the first row, not the selected one")
    func returnPicksFirstElsewhere() throws {
        var picked: [String] = []
        let first = MenuItem("New branch…") { picked.append("new") }
        var current = MenuItem("main") { picked.append("main") }
        current.isSelected = true
        show([.item(first), .item(current)]).keyDown(with: try key(36, "\r"))
        #expect(picked == ["new"])
    }
}
