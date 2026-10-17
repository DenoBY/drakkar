import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

/// `app.py` of `count` lines with line 51 changed, the whole new text known.
private func document(path: String = "app.py", count: Int = 100, extraHunk: Bool = false) -> DiffDocument {
    var patch = [
        "diff --git a/\(path) b/\(path)",
        "--- a/\(path)",
        "+++ b/\(path)",
        "@@ -50,3 +50,3 @@",
        "     start()",
        "-    stop(now=True)",
        "+    stop(now=False)",
        "     done()",
    ]
    if extraHunk { patch += ["@@ -80,1 +80,1 @@", "-    old()", "+    new()"] }
    var lines = (1...count).map { "    step(\($0))" }
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    if extraHunk { lines[79] = "    new()" }
    return DiffDocument(diff: GitParser.unifiedDiff(patch.joined(separator: "\n"))[0], newFileLines: lines)
}

private func makeView(mode: DiffMode = .changes) -> DiffView {
    let view = DiffView(options: DiffView.Options(lines: .review))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.mode = mode
    view.document = document()
    view.layoutSubtreeIfNeeded()
    return view
}

private func dragged(to point: NSPoint) throws -> NSEvent {
    try #require(
        NSEvent.mouseEvent(
            with: .leftMouseDragged,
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
}

@MainActor
@Suite("Diff view reading the same file again")
struct DiffViewReloadTests {
    // Regression: a drag on row 90 trapped once an agent's write left fewer rows (B14).
    @Test("A drag goes on safely after the rows were rebuilt with fewer of them")
    func dragAcrossRebuild() throws {
        let view = makeView(mode: .wholeFile)
        view.drag = DiffDrag(row: 90, inGutter: false, character: 0)
        view.document = document(count: 60)
        #expect(view.drag == nil)

        view.drag = DiffDrag(row: 55, inGutter: false, character: 0)
        view.mode = .changes
        view.handleMouse(.dragged, try dragged(to: NSPoint(x: 100, y: 10)))
        #expect(view.rows.count < 55)
    }

    // Regression: each write of an agent closed the folds, dropped the colours and the notes below lines (B62, B13).
    @Test("The same file read again keeps open folds, colours and views below lines; another file drops them")
    func sameFileKeepsState() async throws {
        let view = makeView()
        await view.syntaxColorsReady()
        #expect(!view.syntaxColors.tokens(for: .new(51)).isEmpty)
        view.expandFold(gap: 0)
        let opened = view.rows.count
        let note = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 30))
        view.setAccessory(note, below: .new(51))

        view.document = document()
        #expect(view.rows.count == opened)
        #expect(!view.syntaxColors.tokens(for: .new(51)).isEmpty)
        #expect(note.superview != nil)

        view.document = document(extraHunk: true)
        #expect(view.rows.count < opened)
        #expect(note.superview != nil)

        view.document = document(path: "other.py")
        #expect(note.superview == nil)
        #expect(view.syntaxColors.tokens(for: .new(51)).isEmpty)
    }

    @Test("A line is found by its text when a write above moved it, and not when it is there twice")
    func lineFoundAgain() {
        let document = document()
        #expect(document.text(of: .new(51)) == "    stop(now=False)")
        #expect(document.text(of: .old(51)) == "    stop(now=True)")
        #expect(document.text(of: .new(500)) == nil)
        #expect(document.onlyLine(withText: "    stop(now=False)", removed: false) == .new(51))
        #expect(document.onlyLine(withText: "    stop(now=True)", removed: true) == .old(51))
        #expect(document.onlyLine(withText: "    gone()", removed: false) == nil)
        var twice = document
        twice.newFileLines?[0] = "    stop(now=False)"
        #expect(twice.onlyLine(withText: "    stop(now=False)", removed: false) == nil)
    }

    @Test("The nearest line left keeps its side, and takes the other side only when its own has none")
    func nearestLine() {
        let document = document(count: 60)
        #expect(document.nearestLine(to: .new(40)) == .new(40))
        #expect(document.nearestLine(to: .new(75)) == .new(60))
        #expect(document.nearestLine(to: .old(70)) == .old(51))
        var emptied = document
        emptied.newFileLines = []
        #expect(emptied.nearestLine(to: .new(52)) == .old(51))
        let added = DiffDocument(diff: FileDiff(change: FileChange(path: "a.py", kind: .added), hunks: []))
        #expect(added.nearestLine(to: .new(3)) == nil)
    }

    // Regression: each write of an agent scrolled the diff back to the cursor (B62).
    @Test("The same file read again keeps the cursor without scrolling to it")
    func sameFileKeepsScroll() {
        let view = makeView(mode: .wholeFile)
        view.keyboardDidChange(true)
        view.placeCursor(on: .new(51))
        view.scrollToY(0)
        let top = view.scrollView.contentView.bounds.minY
        view.document = document()
        #expect(view.scrollView.contentView.bounds.minY == top)
    }
}
