import DrakkarCore
import Foundation
import Testing

/// `app.py` with `lines` as its new text and, with `removed`, those lines of the old file removed from
/// line 51 on, before new line 51.
private func document(_ lines: [String], removed: [String] = []) -> DiffDocument {
    var patch = ["diff --git a/app.py b/app.py", "--- a/app.py", "+++ b/app.py"]
    if removed.isEmpty {
        patch += ["@@ -0,0 +1,1 @@", "+\(lines[0])"]
    } else {
        patch += ["@@ -51,\(removed.count) +50,0 @@"] + removed.map { "-" + $0 }
    }
    return DiffDocument(diff: GitParser.unifiedDiff(patch.joined(separator: "\n"))[0], newFileLines: lines)
}

/// Sixty lines `    step(N)`.
private func steps(_ count: Int = 60) -> [String] {
    (1...count).map { "    step(\($0))" }
}

private func note(on line: Int, code: String, removed: Bool = false) -> LineNote {
    LineNote(
        note: ReviewNote(path: "app.py", line: line, code: code, text: "Why?", isOnRemovedLine: removed),
        onRemovedLine: removed
    )
}

/// A note on new lines `lines`, written on `code` there.
private func rangeNote(_ lines: ClosedRange<Int>, code: [String]) -> LineNote {
    let rows = zip(lines, code).map { DiffExcerpt.Row(kind: .context, text: $1, line: $0) }
    let excerpt = DiffExcerpt(path: "app.py", rows: rows)
    return LineNote(
        note: ReviewNote(
            path: "app.py",
            line: lines.lowerBound,
            code: "",
            text: "These",
            endLine: lines.upperBound,
            block: excerpt.block(asDiff: false, newFileLines: nil)
        ),
        onRemovedLine: false,
        rowLine: lines.upperBound,
        rows: rows
    )
}

@Suite("Notes kept on their code when the file changes")
struct NoteAnchoringTests {
    @Test("A note whose line still holds its code stays")
    func unchanged() {
        let notes = [note(on: 40, code: "    step(40)")]
        #expect(document(steps()).anchor(notes) == notes)
    }

    @Test("Lines written above a note move it down with its code")
    func movedDown() throws {
        let anchored = document(["    a()", "    b()"] + steps()).anchor([note(on: 40, code: "    step(40)")])
        let moved = try #require(anchored.first)
        #expect(moved.note.line == 42)
        #expect(moved.rowLine == 42)
        #expect(!moved.isOutdated)
        #expect(moved.note.code == "    step(40)")
    }

    @Test("Of several lines with the code, the note takes the one nearest its own")
    func nearestOfDuplicates() {
        var lines = steps()
        lines[9] = "    return"
        lines[44] = "    return"
        lines[59] = "    return"
        let anchored = document(["    a()"] + lines).anchor([note(on: 40, code: "    return")])
        #expect(anchored.first?.note.line == 46)
    }

    @Test("A note never moves under a line another note shows under")
    func neverOntoAnotherNote() {
        var lines = steps()
        lines[40] = "    return"
        lines[42] = "    return"
        let staying = note(on: 41, code: "    return")
        let moving = note(on: 42, code: "    return")
        let anchored = document(lines).anchor([staying, moving])
        #expect(anchored[0] == staying)
        #expect(anchored[1].note.line == 43)
        #expect(!anchored[1].isOutdated)
    }

    @Test("A note whose code is gone is kept, outdated, on its line; it is current again once the code is back")
    func outdatedThenBack() throws {
        var lines = steps()
        lines[39] = "    step(forty)"
        let written = note(on: 40, code: "    step(40)")
        let outdated = try #require(document(lines).anchor([written]).first)
        #expect(outdated.isOutdated)
        #expect(outdated.note.line == 40)
        #expect(outdated.rowLine == 40)
        #expect(outdated.note.text == "Why?")
        let back = try #require(document(["    a()"] + steps()).anchor([outdated]).first)
        #expect(!back.isOutdated)
        #expect(back.note.line == 41)
    }

    @Test("An outdated note whose line is gone shows under the nearest line left")
    func outdatedPastTheEnd() throws {
        let outdated = try #require(document(steps(10)).anchor([note(on: 40, code: "    step(40)")]).first)
        #expect(outdated.isOutdated)
        #expect(outdated.note.line == 40)
        #expect(outdated.rowLine == 10)
    }

    @Test("A range moves with its rows, keeping its length; one whose rows changed is outdated")
    func rangeMoved() throws {
        let range = rangeNote(20...22, code: ["    step(20)", "    step(21)", "    step(22)"])
        let moved = try #require(document(["    a()", "    b()", "    c()"] + steps()).anchor([range]).first)
        #expect(moved.note.line == 23)
        #expect(moved.note.endLine == 25)
        #expect(moved.rowLine == 25)
        #expect(!moved.isOutdated)
        #expect(moved.note.block == range.note.block)
        var lines = steps()
        lines[20] = "    changed()"
        let broken = try #require(document(lines).anchor([range]).first)
        #expect(broken.isOutdated)
        #expect(broken.note.line == 20)
    }

    @Test("A note on a removed line stays while the line is removed, and follows it when the old side moved")
    func removedLine() throws {
        let written = note(on: 52, code: "gone()", removed: true)
        let removed = ["keep()", "gone()"]
        #expect(document(steps(), removed: removed).anchor([written]) == [written])
        let moved = try #require(document(steps(), removed: ["x()"] + removed).anchor([written]).first)
        #expect(moved.note.line == 53)
        #expect(moved.rowLine == 53)
        #expect(moved.onRemovedLine)
        #expect(!moved.isOutdated)
        let restored = try #require(document(steps()).anchor([written]).first)
        #expect(restored.isOutdated)
    }

    @Test("Without the new file's lines nothing moves")
    func withoutLines() {
        let notes = [note(on: 40, code: "nothing")]
        var unknown = document(steps())
        unknown.newFileLines = nil
        #expect(unknown.anchor(notes) == notes)
    }

    @Test("An outdated note follows its row through lines written above it when the lines before are known")
    func outdatedFollowsItsRow() throws {
        var before = steps()
        before[39] = "    step(forty)"
        var after = ["    a()", "    b()"] + steps()
        after[41] = "    step(FORTY)"
        let written = note(on: 40, code: "    step(forty)")
        let outdated = try #require(document(after).anchor([written], previousLines: before).first)
        #expect(outdated.isOutdated)
        #expect(outdated.rowLine == 42)
        #expect(outdated.note.line == 40)
    }

    @Test("A note on an empty line whose line is gone is outdated")
    func emptyCode() throws {
        let anchored = try #require(document(steps()).anchor([note(on: 10, code: "")]).first)
        #expect(anchored.isOutdated)
    }

    @Test("A range kept without its rows is found again by the rows of its block")
    func rangeByBlock() throws {
        var range = rangeNote(20...21, code: ["    step(20)", "    step(21)"])
        range.rows = nil
        let moved = try #require(document(["    a()"] + steps()).anchor([range]).first)
        #expect(moved.note.line == 21)
        #expect(moved.note.endLine == 22)
        #expect(!moved.isOutdated)
        var lines = steps()
        lines[19] = "    gone()"
        #expect(document(lines).anchor([range]).first?.isOutdated == true)
    }

    @Test("A line between hunks is in a gap; a hunk's line or a removed line is not")
    func gaps() {
        let doc = document(steps(), removed: ["x()"])
        #expect(doc.isInGap(.new(10)))
        #expect(!doc.isInGap(.old(51)))
        #expect(!doc.isInGap(.new(99)))
        #expect(!document(steps()).isInGap(.new(1)))
    }

    @Test("An outdated note quotes its line with its number then, a range its rows, without their shared indent")
    func writtenCode() {
        let quoted = note(on: 53, code: "        return x").writtenCode
        #expect(quoted == [LineNote.QuotedLine(number: 53, text: "return x")])
        #expect(note(on: 53, code: "").writtenCode.isEmpty)
        #expect(note(on: 53, code: "x").changeWording == "line changed")
        let range = rangeNote(47...49, code: ["    if a:", "        b()", ""])
        #expect(range.changeWording == "lines changed")
        #expect(
            range.writtenCode == [
                LineNote.QuotedLine(number: 47, text: "if a:"),
                LineNote.QuotedLine(number: 48, text: "    b()"),
                LineNote.QuotedLine(number: 49, text: ""),
            ]
        )
        var removed = range
        removed.rows = [
            DiffExcerpt.Row(kind: .removed, text: "  old()", line: 47),
            DiffExcerpt.Row(kind: .added, text: "  new()", line: 47),
        ]
        #expect(
            removed.writtenCode == [
                LineNote.QuotedLine(number: nil, text: "old()"), LineNote.QuotedLine(number: 47, text: "new()"),
            ]
        )
    }

    @Test("A note on a rewritten line does not jump to the same text that was there before, as `}` nearby")
    func noJumpToOldDuplicate() throws {
        var before = steps()
        before[39] = "}"
        before[42] = "}"
        var after = before
        after[39] = "    done()"
        let anchored = try #require(document(after).anchor([note(on: 40, code: "}")], previousLines: before).first)
        #expect(anchored.isOutdated)
        #expect(anchored.rowLine == 40)
    }

    @Test("Code cut and written lower down takes its note along, through the lines before")
    func movedCode() throws {
        let before = steps()
        var after = steps()
        let line = after.remove(at: 9)
        after.insert(line, at: 49)
        let anchored = try #require(
            document(after).anchor([note(on: 10, code: "    step(10)")], previousLines: before).first
        )
        #expect(!anchored.isOutdated)
        #expect(anchored.note.line == 50)
    }

    @Test("The same code farther than the window is other code")
    func beyondWindow() throws {
        var lines = steps(300)
        lines[279] = "    special()"
        let anchored = try #require(document(lines).anchor([note(on: 20, code: "    special()")]).first)
        #expect(anchored.isOutdated)
        var near = steps(300)
        near[99] = "    special()"
        #expect(document(near).anchor([note(on: 20, code: "    special()")]).first?.note.line == 100)
    }

    @Test("Notes of a file left without lines keep rows of their own")
    func emptiedFileKeepsDistinctRows() {
        let notes = [note(on: 10, code: "    step(10)"), note(on: 20, code: "    step(20)"), note(on: 30, code: "x")]
        let empty = DiffDocument(diff: document(steps()).diff, newFileLines: [])
        let anchored = empty.anchor(notes, previousLines: steps())
        #expect(anchored.allSatisfy { $0.isOutdated })
        #expect(Set(anchored.map(\.rowID)).count == 3)
    }
}
