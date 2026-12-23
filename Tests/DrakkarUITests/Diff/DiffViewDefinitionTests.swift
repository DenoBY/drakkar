import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTestSupport
import Testing

@testable import DrakkarUI

/// `app.py` with line 51 changed: the removed `stop(now=True)`, the added `stop(now=False)`; lines 51 and 52
/// (`    done()`) have a word at the same columns.
private func document() -> DiffDocument {
    let patch = [
        "diff --git a/app.py b/app.py",
        "--- a/app.py",
        "+++ b/app.py",
        "@@ -50,3 +50,3 @@",
        "     start()",
        "-    stop(now=True)",
        "+    stop(now=False)",
        "     done()",
    ]
    var lines = (1...100).map { "    step(\($0))" }
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    return DiffDocument(diff: GitParser.unifiedDiff(patch.joined(separator: "\n"))[0], newFileLines: lines)
}

private func makeView() -> DiffView {
    let view = DiffView(options: DiffView.Options(lines: .review))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.document = document()
    view.layoutSubtreeIfNeeded()
    return view
}

/// Answers that the definitions are known on the lines given, zero-based, and records what it was asked.
private final class Definitions: DiffDefinitionProvider {
    var known: Set<Int> = []
    var asked: [BufferPosition] = []
    var opened: [(position: BufferPosition, quietly: Bool)] = []

    /// Whether the server can be asked, and why it cannot; a provider may have nothing to say.
    var canAsk = true
    var refusal: DefinitionRefusal?

    func diffViewCanAskDefinitions(_ diffView: DiffView) -> Bool { canAsk }

    func diffViewDefinitionRefusal(_ diffView: DiffView) -> DefinitionRefusal? { refusal }

    func diffView(_ diffView: DiffView, hasDefinitionAt position: BufferPosition) async -> Bool {
        asked.append(position)
        return known.contains(position.line)
    }

    func diffView(_ diffView: DiffView, goToDefinitionAt position: BufferPosition, quietly: Bool) {
        opened.append((position, quietly))
    }
}

/// The middle of the word at UTF-16 `range` of a line's row, in the content's points.
@MainActor
private func point(of line: DiffLineID, _ range: Range<Int>, in view: DiffView) throws -> NSPoint {
    let row = try #require(view.table.index(of: line))
    let span = try #require(view.content.codeSpan(row: row, range: range))
    return NSPoint(
        x: (span.lowerBound + span.upperBound) / 2,
        y: view.content.layout.top(of: row) + view.metrics.rowHeight / 2
    )
}

@MainActor
private func commandClick(at point: NSPoint, in view: DiffView) throws -> NSEvent {
    try #require(
        NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: view.content.convert(point, to: nil),
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
    )
}

private func titles(_ entries: [MenuEntry]) -> [String] {
    entries.compactMap { entry in
        guard case .item(let item) = entry else { return nil }
        return item.title
    }
}

@MainActor
@Suite("Diff ⌘-hover link and Go to definition")
struct DiffViewDefinitionTests {
    @Test("⌘ over a word with a definition draws it as a link; a ⌘-click on it goes there and picks nothing")
    func commandClickOnLink() async throws {
        let view = makeView()
        let definitions = Definitions()
        definitions.known = [50]
        view.definitions = definitions
        let stop = try point(of: .new(51), 4..<8, in: view)

        view.hoverDefinition(at: stop, flags: .command)
        #expect(await eventually { view.content.definitionLink != nil })
        #expect(view.content.definitionLink?.row == view.table.index(of: .new(51)))
        #expect(view.content.definitionLink?.range == 4..<8)
        #expect(definitions.asked == [BufferPosition(line: 50, column: 4)])

        view.handleMouse(.down, try commandClick(at: stop, in: view))
        #expect(definitions.opened.map(\.position) == [BufferPosition(line: 50, column: 4)])
        #expect(definitions.opened.first?.quietly == false)
        #expect(view.drag == nil)
        #expect(view.picks.cursor == nil)
        #expect(view.content.definitionLink == nil)
    }

    @Test("⌘ over a word while the server indexes says so in the tooltip; a ⌘-click goes nowhere and picks nothing")
    func serverStillIndexing() throws {
        let view = makeView()
        let definitions = Definitions()
        definitions.canAsk = false
        definitions.refusal = .waits(server: "pyright", isIndexing: true)
        view.definitions = definitions
        let stop = try point(of: .new(51), 4..<8, in: view)

        view.hoverDefinition(at: stop, flags: [])
        #expect(view.content.toolTip == nil)
        view.hoverDefinition(at: stop, flags: .command)
        #expect(view.content.toolTip == "pyright is still indexing")
        #expect(view.content.definitionLink == nil)

        view.handleMouse(.down, try commandClick(at: stop, in: view))
        #expect(definitions.opened.isEmpty)
        #expect(definitions.asked.isEmpty)
        #expect(view.picks.cursor == nil)

        definitions.canAsk = true
        definitions.refusal = nil
        view.hoverDefinition(at: stop, flags: .command)
        #expect(view.content.toolTip == nil)
    }

    @Test(
        "A reason that waiting does not end stays out of the tooltip; a ⌘-click takes it and picks nothing",
        arguments: [
            DefinitionRefusal.noServer(server: "pyright", language: "Python"), .stopped(server: "pyright"),
            .unsaved(file: "app.py"),
        ]
    )
    func refusedForGood(refusal: DefinitionRefusal) throws {
        let view = makeView()
        let definitions = Definitions()
        definitions.canAsk = false
        definitions.refusal = refusal
        view.definitions = definitions
        let stop = try point(of: .new(51), 4..<8, in: view)
        view.hoverDefinition(at: stop, flags: .command)
        #expect(view.content.toolTip == nil)
        view.handleMouse(.down, try commandClick(at: stop, in: view))
        #expect(definitions.opened.isEmpty)
        #expect(view.picks.cursor == nil)
        withExtendedLifetime(definitions) {}
    }

    @Test("Without a server to ask and nothing to say a ⌘-click is a plain click")
    func silentWithoutReason() throws {
        let view = makeView()
        let definitions = Definitions()
        definitions.canAsk = false
        view.definitions = definitions
        let stop = try point(of: .new(51), 4..<8, in: view)
        view.handleMouse(.down, try commandClick(at: stop, in: view))
        #expect(definitions.opened.isEmpty)
        #expect(view.picks.cursor != nil)
        withExtendedLifetime(definitions) {}
    }

    @Test("A removed line, a commit's file and a diff without a provider have no links")
    func noLinks() throws {
        let view = makeView()
        #expect(view.definitionWord(at: try point(of: .new(51), 4..<8, in: view)) == nil)

        let definitions = Definitions()
        view.definitions = definitions
        #expect(view.definitionWord(at: try point(of: .old(51), 4..<8, in: view)) == nil)
        #expect(view.definitionWord(at: try point(of: .new(51), 4..<8, in: view))?.range == 4..<8)

        view.revision = "a41c9e2"
        view.document = document()
        #expect(view.definitionWord(at: try point(of: .new(51), 4..<8, in: view)) == nil)
        withExtendedLifetime(definitions) {}
    }

    @Test("Go to definition is in the line menu only with a provider, on the word right-clicked")
    func menuItem() throws {
        let view = makeView()
        let stop = view.content.convert(try point(of: .new(51), 4..<8, in: view), to: nil)
        view.placeCursor(on: .new(51))
        #expect(!titles(try #require(view.lineMenuEntries(at: stop))).contains("Go to definition"))

        let definitions = Definitions()
        view.definitions = definitions
        let entries = try #require(view.lineMenuEntries(at: stop))
        #expect(titles(entries).contains("Go to definition"))
        #expect(view.definitionPosition(atWindowPoint: stop) == BufferPosition(line: 50, column: 4))
    }

    @Test("Answers for the same columns of different lines do not mix")
    func answersPerLine() async throws {
        let view = makeView()
        let definitions = Definitions()
        definitions.known = [50]
        view.definitions = definitions
        let stop = try point(of: .new(51), 4..<8, in: view)
        let done = try point(of: .new(52), 4..<8, in: view)

        view.hoverDefinition(at: done, flags: .command)
        let word = try #require(view.definitionWord(at: done)).offsets
        #expect(await eventually { view.definitionHover.link.answer(for: word) == false })
        #expect(definitions.asked.count == 1)
        #expect(view.content.definitionLink == nil)

        view.hoverDefinition(at: stop, flags: .command)
        #expect(await eventually { view.content.definitionLink?.row == view.table.index(of: .new(51)) })

        view.hoverDefinition(at: done, flags: .command)
        #expect(view.content.definitionLink == nil)
        #expect(definitions.asked.map(\.line) == [51, 50])
        // A word answered "nothing" stays a plain click.
        view.handleMouse(.down, try commandClick(at: done, in: view))
        #expect(definitions.opened.isEmpty)
        #expect(view.picks.cursor != nil)
    }
}
