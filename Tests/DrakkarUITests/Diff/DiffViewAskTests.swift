import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

private func makeView() -> DiffView {
    let patch = [
        "diff --git a/app.py b/app.py",
        "--- a/app.py",
        "+++ b/app.py",
        "@@ -50,4 +50,4 @@ def run():",
        "     start()",
        "-    stop(now=True)",
        "-    wait()",
        "+    stop(now=False)",
        "     done()",
        "+    log()",
    ]
    var lines = (1...100).map { "    step(\($0))" }
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    lines[52] = "    log()"
    let view = DiffView(options: DiffView.Options(lines: .review))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.document = DiffDocument(diff: GitParser.unifiedDiff(patch.joined(separator: "\n"))[0], newFileLines: lines)
    view.layoutSubtreeIfNeeded()
    return view
}

private final class Recorder: DiffViewDelegate {
    var told: [AskCode?] = []
    var asked: [AskCode] = []

    func diffViewDidChangeSelection(_ diffView: DiffView) {
        told.append(diffView.selectedCode)
    }

    func diffView(_ diffView: DiffView, askAbout code: AskCode) {
        asked.append(code)
    }
}

private func item(_ title: String, in entries: [MenuEntry]) -> MenuItem? {
    entries.compactMap { entry -> MenuItem? in
        guard case .item(let item) = entry, item.title == title else { return nil }
        return item
    }.first
}

@MainActor
@Suite("Ask from Review's diff")
struct DiffViewAskTests {
    @Test("Picked code is blue while the diff has the keyboard, and grey once Ask's field takes it")
    func selectionGreysWithoutTheKeyboard() {
        let view = makeView()
        let window = NSWindow(contentRect: view.frame, styleMask: [], backing: .buffered, defer: true)
        window.contentView?.addSubview(view)
        window.makeFirstResponder(view)
        view.selectAll(nil)
        #expect(view.content.selectionColor == Theme.Color.diffSelection.nsColor)
        window.makeFirstResponder(nil)
        #expect(view.content.selectionColor == Theme.Color.surfaceSelected.nsColor)
        #expect(view.content.selectedRows != nil)
    }

    @Test("Selected rows tell Ask their new-file lines and code; the cursor's line alone tells nothing")
    func selectionTellsAsk() {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        view.placeCursor(on: .new(52))
        #expect(view.selectedCode == nil)
        #expect(recorder.told.isEmpty)

        view.selectLines(from: .old(51), to: .new(52))
        let code = AskCode(path: "app.py", lines: 51...52, text: "    stop(now=False)\n    done()")
        #expect(view.selectedCode == code)
        #expect(recorder.told == [code])

        view.placeCursor(on: .new(53))
        #expect(recorder.told == [code, nil])
    }

    @Test("Ask about lines sits after Add note without its shortcut and asks about the pick")
    func menuItem() throws {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        view.selectLines(from: .new(51), to: .new(53))
        let entries = try #require(view.lineMenuEntries(at: nil))
        let titles = entries.compactMap { entry -> String? in
            guard case .item(let item) = entry else { return nil }
            return item.title
        }
        let note = try #require(titles.firstIndex(of: "Add note to lines 51–53…"))
        #expect(titles[note + 1] == "Ask about lines 51–53")
        let ask = try #require(item("Ask about lines 51–53", in: entries))
        #expect(ask.key == nil)
        #expect(item("Clear selection", in: entries) != nil)
        ask.action?()
        #expect(recorder.asked.map(\.lines) == [51...53])

        view.revision = "a41c9e2"
        #expect(item("Ask about lines 51–53", in: try #require(view.lineMenuEntries(at: nil))) == nil)
    }

    @Test("With nothing selected the menu asks about the file, on a removed line too; the rest is of the cursor's line")
    func menuWithoutSelection() throws {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        view.placeCursor(on: .new(52))
        let entries = try #require(view.lineMenuEntries(at: nil))
        #expect(item("Add note to line 52…", in: entries) != nil)
        #expect(item("Open in editor at line 52", in: entries) != nil)
        #expect(item("Clear selection", in: entries) == nil)
        try #require(item("Ask about file", in: entries)).action?()

        view.placeCursor(on: .old(51))
        let onRemovedLine = try #require(view.lineMenuEntries(at: nil))
        try #require(item("Ask about file", in: onRemovedLine)).action?()
        #expect(recorder.asked == [AskCode(path: "app.py"), AskCode(path: "app.py")])
    }

    @Test("A right click off the selection moves the cursor and selects nothing; one on it keeps it")
    func rightClick() throws {
        let view = makeView()
        view.selectLines(from: .new(51), to: .new(52))
        try rightClick(on: .new(52), in: view)
        #expect(view.selectedCode?.lines == 51...52)
        try rightClick(on: .new(53), in: view)
        #expect(view.selectedCode == nil)
        #expect(view.pick?.rows.map(\.newNumber) == [53])
    }

    private func rightClick(on line: DiffLineID, in view: DiffView) throws {
        let row = try #require(view.table.index(of: line))
        let inContent = NSPoint(x: 200, y: view.content.layout.top(of: row) + 4)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: view.content.convert(inContent, to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        view.handleMouse(.right, event)
    }
}
