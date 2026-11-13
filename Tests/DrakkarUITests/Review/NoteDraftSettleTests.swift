import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

/// `app.py` with `lines` as its new text: its first line added, or with `removed` set, line 51 of the
/// old file removed before new line 51.
private func document(_ lines: [String], removed: String? = nil) -> DiffDocument {
    var patch = ["diff --git a/app.py b/app.py", "--- a/app.py", "+++ b/app.py"]
    if let removed {
        patch += ["@@ -51,1 +50,0 @@", "-\(removed)"]
    } else {
        patch += ["@@ -0,0 +1,1 @@", "+\(lines[0])"]
    }
    return DiffDocument(diff: GitParser.unifiedDiff(patch.joined(separator: "\n"))[0], newFileLines: lines)
}

/// Sixty lines `    step(N)`.
private func steps(_ count: Int = 60) -> [String] {
    (1...count).map { "    step(\($0))" }
}

private func place(_ line: DiffLineID, rowText: String?, range: Bool = false) -> NoteDraft.Place {
    var place = NoteDraft.Place(line: 0, onRemovedLine: false, rowText: rowText)
    place.lineID = line
    if range {
        let excerpt = DiffExcerpt(path: "app.py", rows: [DiffExcerpt.Row(kind: .context, text: "x", line: 1)])
        place.range = NoteRange(excerpt: excerpt, block: "x")
    }
    return place
}

@MainActor
@Suite("Where a note draft goes when its file is read again")
struct NoteDraftSettleTests {
    @Test("A line still there as it was keeps the draft")
    func unchangedLine() {
        let draft = place(.new(40), rowText: "    step(40)")
        #expect(document(steps()).settle(draft, notedLines: []) == draft)
    }

    @Test("A line moved by a write above it, found once, takes the draft along")
    func movedOnce() {
        let draft = place(.new(40), rowText: "    step(40)")
        let settled = document(["    a()", "    b()"] + steps()).settle(draft, notedLines: [])
        #expect(settled.lineID == .new(42))
        #expect(settled.rowText == "    step(40)")
    }

    @Test("A line found twice goes to the nearest line, with that line's text")
    func movedTwice() {
        var lines = steps()
        lines[9] = "    twice()"
        lines[49] = "    twice()"
        lines[29] = "    other()"
        let settled = document(lines).settle(place(.new(30), rowText: "    twice()"), notedLines: [])
        #expect(settled.lineID == .new(30))
        #expect(settled.rowText == "    other()")
    }

    @Test("A range draft is not followed by text once its last row moved")
    func rangeNotFollowed() {
        let draft = place(.new(40), rowText: "    step(40)", range: true)
        let settled = document(["    a()", "    b()"] + steps()).settle(draft, notedLines: [])
        #expect(settled.lineID == .new(40))
        #expect(settled.rowText == "    step(38)")
        #expect(settled.range == draft.range)
    }

    @Test("A draft on a removed line goes to a new-file line once no removed line is left")
    func removedLineGone() {
        let draft = place(.old(51), rowText: "    stop()")
        #expect(document(steps(), removed: "    stop()").settle(draft, notedLines: []) == draft)
        let settled = document(steps()).settle(draft, notedLines: [])
        #expect(settled.lineID == .new(51))
        #expect(settled.rowText == "    step(51)")
    }

    @Test("A draft never lands on a line with a saved note")
    func avoidsNotedLines() {
        let lastLineGone = document(steps(18)).settle(place(.new(19), rowText: "    step(19)"), notedLines: [.new(18)])
        #expect(lastLineGone.lineID == .new(17))
        #expect(lastLineGone.rowText == "    step(17)")
        let moved = document(["    a()"] + steps()).settle(
            place(.new(40), rowText: "    step(40)"),
            notedLines: [.new(41)]
        )
        #expect(moved.lineID == .new(40))
    }

    @Test("An edit of a saved note stays on its line while the line is there")
    func editStays() {
        let draft = place(.new(40), rowText: nil)
        #expect(document(steps()).settle(draft, notedLines: []) == draft)
        let settled = document(steps()).settle(place(.new(75), rowText: nil), notedLines: [])
        #expect(settled.lineID == .new(60))
        #expect(settled.rowText == nil)
    }
}
