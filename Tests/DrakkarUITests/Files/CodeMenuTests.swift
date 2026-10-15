import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Editor context menu")
struct CodeMenuTests {
    private final class Commands: CodeTextViewCommands {
        var context = CodeMenuContext(path: "/repo/daemon/conn.py")

        func codeViewSave() {}
        func codeViewFind(replace: Bool) {}
        func codeViewFindNext(backwards: Bool) {}
        func codeViewCancel() -> Bool { false }
        func codeViewGoToDefinition(at offset: Int) {}
        func codeViewHover(at offset: Int?, isCommandDown: Bool) {}
        func codeViewCommandClick(at offset: Int) -> Bool { false }
        func codeViewNavigate(back: Bool) {}
        func codeViewCompletionKey(_ key: CodeTextView.CompletionKey) -> Bool { false }
        func codeViewRequestCompletion() {}
        func codeViewNextPlaceholder() -> Bool { false }
        func codeViewMenuWillOpen() -> CodeMenuContext { context }
        func codeViewOpenInReview() {}
        func codeViewFocusLost() {}
    }

    private static let systemTitles = [
        "Share", "Spelling", "Substitutions", "Speech", "Layout Orientation", "AutoFill", "Writing Tools",
        "Services", "Look Up", "Font", "Transformations",
    ]

    private func rows(_ entries: [MenuEntry]) -> [(title: String, isEnabled: Bool)] {
        entries.compactMap { entry in
            guard case .item(let item) = entry else { return nil }
            return (item.title, item.isEnabled)
        }
    }

    @Test("The system's text menu is gone, for a right-click and by default")
    func noSystemMenu() throws {
        let view = CodeTextView.make()
        view.string = "let answer = 42"
        view.setSelectedRange(NSRange(location: 4, length: 6))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        #expect(view.menu(for: event) == nil)
        #expect(view.menu == nil)
        #expect(CodeTextView.defaultMenu == nil)
        let titles = rows(view.contextMenuEntries()).map(\.title)
        for system in Self.systemTitles {
            #expect(!titles.contains { $0.hasPrefix(system) }, "\(system)")
        }
    }

    @Test("Our rows: editing, definition with a server, Review for a changed file, Copy path")
    func ourRows() {
        let view = CodeTextView.make()
        let commands = Commands()
        view.commands = commands
        view.string = "let answer = 42"
        view.setSelectedRange(NSRange(location: 0, length: 0))
        let plain = rows(view.contextMenuEntries())
        #expect(plain.map(\.title) == ["Cut", "Copy", "Paste", "Find…", "Replace…", "Copy path"])
        #expect(plain.first { $0.title == "Copy" }?.isEnabled == false)

        commands.context = CodeMenuContext(hasDefinition: true, review: .unchanged, path: "/repo/a.py")
        view.setSelectedRange(NSRange(location: 4, length: 6))
        let full = rows(view.contextMenuEntries())
        #expect(
            full.map(\.title)
                == ["Cut", "Copy", "Paste", "Go to definition", "Find…", "Replace…", "Open in Review", "Copy path"]
        )
        #expect(full.first { $0.title == "Copy" }?.isEnabled == true)
        #expect(full.first { $0.title == "Open in Review" }?.isEnabled == false)

        commands.context.review = .changed
        #expect(rows(view.contextMenuEntries()).first { $0.title == "Open in Review" }?.isEnabled == true)
    }
}
