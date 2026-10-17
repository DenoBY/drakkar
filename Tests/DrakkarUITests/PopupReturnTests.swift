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

    /// The rows of the "+" menu (Shell lit) or of a split menu (nothing lit), as the strip builds them.
    private func agentMenu(plus: Bool, _ picked: @escaping (AgentKind) -> Void) -> PopupMenu {
        show(TabStripView.agentRows(shellHint: "", claudeHint: "", selectsShell: plus, pick: picked))
    }

    @Test("The strip's rows: Claude on 1 above Shell on 2, Shell lit only in +", arguments: [true, false])
    func agentRowOrder(plus: Bool) throws {
        let items = TabStripView.agentRows(shellHint: "", claudeHint: "", selectsShell: plus) { _ in }
            .compactMap { entry -> MenuItem? in
                if case .item(let item) = entry { item } else { nil }
            }
        #expect(items.map(\.title) == ["Claude", "Shell"])
        #expect(items.map(\.accessKey) == ["1", "2"])
        #expect(items.map(\.isSelected) == [false, plus])
    }

    @Test("↵ with nothing highlighted opens a shell in + and in the split menus", arguments: [true, false])
    func returnOpensShell(plus: Bool) throws {
        var picked: [AgentKind] = []
        agentMenu(plus: plus) { picked.append($0) }.keyDown(with: try key(36, "\r"))
        #expect(picked == [.shell])
    }

    @Test("The first ↓ highlights Shell, the row ↵ picks; the next one Claude")
    func arrowStartsAtReturnDefault() throws {
        var picked: [AgentKind] = []
        let first = agentMenu(plus: true) { picked.append($0) }
        first.keyDown(with: try key(125, ""))
        first.keyDown(with: try key(36, "\r"))
        let second = agentMenu(plus: true) { picked.append($0) }
        second.keyDown(with: try key(125, ""))
        second.keyDown(with: try key(125, ""))
        second.keyDown(with: try key(36, "\r"))
        #expect(picked == [.shell, .claude])
    }

    @Test("1 opens claude and 2 a shell")
    func digitsPick() throws {
        var picked: [AgentKind] = []
        agentMenu(plus: true) { picked.append($0) }.keyDown(with: try key(18, "1"))
        agentMenu(plus: true) { picked.append($0) }.keyDown(with: try key(19, "2"))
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
