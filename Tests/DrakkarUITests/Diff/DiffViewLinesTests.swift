import AppKit
import DrakkarModel
import DrakkarUI
import Testing

private let patch = [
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
].joined(separator: "\n")

private func makeView(mode: DiffMode = .changes) -> DiffView {
    var lines = (1...100).map { "    step(\($0))" }
    lines[48] = "def run():"
    lines[49] = "    start()"
    lines[50] = "    stop(now=False)"
    lines[51] = "    done()"
    lines[52] = "    log()"
    let view = DiffView(options: DiffView.Options(lines: .review))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
    view.mode = mode
    view.document = DiffDocument(diff: GitParser.unifiedDiff(patch)[0], newFileLines: lines)
    view.layoutSubtreeIfNeeded()
    return view
}

private final class Recorder: DiffViewDelegate {
    var copies: [String] = []
    var notes: [DiffPick] = []
    var lineNotes: [DiffRowLine] = []

    func diffView(_ diffView: DiffView, didCopy title: String, detail: String) {
        copies.append(title)
    }

    func diffView(_ diffView: DiffView, didAskNoteOn pick: DiffPick) {
        notes.append(pick)
    }

    func diffView(_ diffView: DiffView, didClickLineNumberOf line: DiffRowLine) {
        lineNotes.append(line)
    }
}

/// The three copy keys: ⌘C, ⇧⌘C and ⌥⇧⌘C.
enum CopyKey: CaseIterable, Sendable {
    case code, reference, referenceWithCode

    @MainActor
    func copy(in view: DiffView) {
        switch self {
        case .code: view.copy(nil)
        case .reference: view.copyReference()
        case .referenceWithCode: view.copyReferenceWithCode()
        }
    }
}

@Suite("Diff line cursor and picks")
struct DiffViewLinesTests {
    @Test("A pick of removed and added rows refers to the new lines they stand for")
    func mixedPick() throws {
        let view = makeView()
        view.selectLines(from: .old(51), to: .new(51))
        let pick = try #require(view.pick)
        #expect(pick.rows.map(\.kind) == [.removed, .removed, .added])
        #expect(pick.excerpt.reference == "@app.py#L51")
        #expect(pick.block.hasPrefix("```diff\n-    stop(now=True)\n-    wait()\n+    stop(now=False)\n```"))
    }

    @Test("Final keeps only the new lines of a selection, and Changes brings the removed ones back")
    func selectionAcrossModes() throws {
        let view = makeView()
        view.selectLines(from: .old(51), to: .new(52))
        view.mode = .final
        let final = try #require(view.pick)
        #expect(final.rows.map(\.newNumber) == [51, 52])
        #expect(final.block.hasPrefix("```python\n"))
        view.mode = .changes
        #expect(view.pick?.rows.count == 4)
    }

    @Test("The cursor's line is the pick without a selection; ] moves it to the next change")
    func cursorPick() throws {
        let view = makeView()
        view.placeCursor(on: .new(50))
        #expect(view.pick?.excerpt.reference == "@app.py#L50")
        view.goToChange(forward: true)
        #expect(view.pick?.rows.first?.id == .old(51))
        view.goToChange(forward: true)
        #expect(view.pick?.rows.first?.id == .new(53))
        view.goToChange(forward: false)
        #expect(view.pick?.rows.first?.id == .old(51))
    }

    @Test("Each file keeps its cursor: it comes back when the file shows again")
    func cursorPerFile() {
        let view = makeView()
        let first = view.document
        view.placeCursor(on: .new(52))
        view.document = DiffDocument(
            diff: GitParser.unifiedDiff(patch.replacingOccurrences(of: "app.py", with: "b.py"))[0]
        )
        #expect(view.pick == nil)
        view.document = first
        #expect(view.pick?.rows.first?.id == .new(52))
    }

    @Test("The same path from a commit is another file: its own cursor, and the working copy's comes back")
    func cursorPerRevision() {
        let view = makeView()
        let working = view.document
        view.placeCursor(on: .new(52))
        view.revision = "a41c9e2"
        view.document = working
        #expect(view.pick == nil)
        view.placeCursor(on: .new(50))
        view.revision = nil
        view.document = working
        #expect(view.pick?.rows.first?.id == .new(52))
        view.revision = "a41c9e2"
        view.document = working
        #expect(view.pick?.rows.first?.id == .new(50))
    }

    @Test("⇧⌘C and ⌥⇧⌘C on a commit's rows name the commit after the reference")
    func copyingFromCommit() {
        let view = makeView()
        let working = view.document
        view.revision = "a41c9e2"
        view.document = working
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.pasteboard = board
        view.selectLines(from: .new(51), to: .new(53))
        view.copyReference()
        #expect(board.string(forType: .string) == "@app.py#L51-53 (a41c9e2)")
        view.selectLines(from: .new(51), to: .new(53))
        view.copyReferenceWithCode()
        #expect(board.string(forType: .string)?.hasPrefix("@app.py#L51-53 (a41c9e2)\n```diff\n+") == true)
    }

    @Test("Copying goes to the clipboard and is confirmed")
    func copying() {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.pasteboard = board
        view.selectLines(from: .new(51), to: .new(53))
        view.copyReference()
        #expect(board.string(forType: .string) == "@app.py#L51-53")
        view.selectLines(from: .new(51), to: .new(53))
        view.copy(nil)
        #expect(board.string(forType: .string) == "    stop(now=False)\n    done()\n    log()")
        view.selectLines(from: .new(51), to: .new(53))
        view.copyReferenceWithCode()
        #expect(board.string(forType: .string)?.hasPrefix("@app.py#L51-53\n```diff\n+") == true)
        #expect(recorder.copies == ["Copied @app.py#L51-53", "Copied the code of L51-53", "Copied @app.py#L51-53"])
    }

    @Test(
        "Every copy drops the selection and leaves the cursor on its last row",
        arguments: [CopyKey.code, .reference, .referenceWithCode]
    )
    func copyingDropsSelection(key: CopyKey) {
        let view = makeView()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.pasteboard = board
        // Picked upwards: the cursor starts on the top row and ends on the bottom one.
        view.selectLines(from: .new(53), to: .old(51))
        key.copy(in: view)
        #expect(view.pick?.rows.map(\.id) == [.new(53)])
    }

    @Test("After a copy the next one takes only the cursor's line")
    func copyAfterCopy() {
        let view = makeView()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.pasteboard = board
        view.selectLines(from: .new(50), to: .new(52))
        view.copy(nil)
        view.copyReference()
        #expect(board.string(forType: .string) == "@app.py#L52")
    }

    @Test("A note on several rows asks for a range note, on one row for a line note")
    func notes() {
        let view = makeView()
        let recorder = Recorder()
        view.delegate = recorder
        view.selectLines(from: .old(51), to: .new(52))
        view.askNote()
        #expect(recorder.notes.first?.excerpt.label == "L51-52")
        view.placeCursor(on: .old(52))
        view.askNote()
        #expect(recorder.lineNotes.map(\.id) == [.old(52)])
    }
}
