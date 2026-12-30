import DrakkarModel
import Foundation
import Testing

@Suite("Numbers out of bounds in what is kept")
struct NumberBoundsTests {
    /// `value` as read again with `marker`, a number in its JSON, replaced by `number`.
    private func reread<Value: Codable>(_ value: Value, _ marker: Int, as number: String) throws -> Value {
        let json = try #require(String(bytes: try JSONEncoder().encode(value), encoding: .utf8))
        #expect(json.contains(":\(marker)"))
        let changed = json.replacingOccurrences(of: ":\(marker)", with: ":" + number)
        return try JSONDecoder().decode(Value.self, from: Data(changed.utf8))
    }

    private func note(_ text: String, line: Int, endLine: Int? = nil, rowLine: Int? = nil) -> LineNote {
        LineNote(
            note: ReviewNote(path: "a", line: line, code: "one", text: text, endLine: endLine, block: "```\none\n```"),
            onRemovedLine: false,
            rowLine: rowLine
        )
    }

    @Test(
        "A note or draft on a line no file has costs only itself",
        arguments: ["-9223372036854775808", "-1", "1000000001", "9223372036854775807"]
    )
    func notes(number: String) throws {
        let good = note("stays", line: 3)
        let bad = [note("line", line: 777), note("end", line: 3, endLine: 777), note("row", line: 3, rowLine: 777)]
        let drafts = [
            "good": NoteDraft(place: NoteDraft.Place(line: 3, onRemovedLine: false), text: "stays"),
            "bad": NoteDraft(place: NoteDraft.Place(line: 777, onRemovedLine: false), text: "line"),
        ]
        let read = try reread(CopyReviewNotes(notes: bad + [good], drafts: drafts), 777, as: number)
        #expect(read.notes == [good])
        #expect(read.drafts.keys.sorted() == ["good"])
    }

    @Test("A range that ends before it starts is no note")
    func endBeforeStart() throws {
        #expect(try reread(CopyReviewNotes(notes: [note("end", line: 3, endLine: 777)]), 777, as: "2").notes.isEmpty)
    }

    @Test("A note as far as one may be is looked for in its file")
    func farthestNotes() {
        let (first, last) = (NumberBounds.line.lowerBound, NumberBounds.line.upperBound)
        let row = DiffExcerpt.Row(kind: .context, text: "one", line: last)
        var range = note("range", line: first, endLine: last, rowLine: last)
        range.rows = [row]
        let document = DiffDocument(
            diff: GitParser.unifiedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,1 @@\n+one")[0],
            newFileLines: ["one", "two"]
        )
        let notes = [note("first", line: first), note("last", line: last), range]
        for previous in [nil, ["two"]] {
            #expect(document.anchor(notes, previousLines: previous).count == notes.count)
        }
    }

    @Test("A task whose number or date no task can have is left out, and the next one gets its number")
    func tasks() throws {
        let (good, bad) = (Date(timeIntervalSince1970: 0), Date(timeIntervalSinceReferenceDate: 888))
        var replica = BacklogReplica(id: "one")
        let added = [
            BacklogTask(number: 1, title: "Stays", createdAt: good),
            BacklogTask(number: 777, title: "Number", createdAt: good),
            BacklogTask(number: 3, title: "Date", createdAt: bad),
        ]
        _ = replica.change(BacklogChanges(tasks: added.map { .added($0, after: nil) }, nextNumber: 4), now: 1)
        for (number, date) in [("9223372036854775807", "1e300"), ("0", "-1e300"), ("4503599627370497", "1e12")] {
            var read = try reread(try reread(replica, 777, as: number), 888, as: date)
            #expect(read.backlog.tasks.map(\.title) == ["Stays"])
            let next = read.backlog.nextNumber
            let new = BacklogTask(number: next, title: "New", createdAt: good)
            _ = read.change(BacklogChanges(tasks: [.added(new, after: nil)], nextNumber: next + 1), now: 2)
            #expect(read.backlog.tasks.map(\.title).contains("New"))
        }
    }

    @Test("A change with a number no task can have does not read", arguments: ["-1", "9223372036854775807"])
    func changes(number: String) {
        let task = BacklogTask(number: 777, title: "t", createdAt: Date(timeIntervalSince1970: 0))
        #expect(throws: (any Error).self) {
            try reread(BacklogChanges(tasks: [.added(task, after: nil)], nextNumber: 1), 777, as: number)
        }
        #expect(throws: (any Error).self) { try reread(BacklogChanges(tasks: [], nextNumber: 777), 777, as: number) }
    }
}
