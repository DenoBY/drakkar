import DrakkarCore
import Foundation
import Testing

struct TextSyncTests {
    /// Applies a content change as a server does: UTF-16 positions, ranges replaced in order.
    private func apply(_ change: TextDocumentContentChange, to text: String) -> String {
        guard let range = change.range else { return change.text }
        let string = text as NSString
        func offset(_ position: LSPPosition) -> Int {
            var location = 0
            for _ in 0..<position.line {
                let next = string.range(of: "\n", range: NSRange(location: location, length: string.length - location))
                guard next.location != NSNotFound else { return string.length }
                location = NSMaxRange(next)
            }
            return min(location + position.character, string.length)
        }
        let start = offset(range.start)
        let replaced = NSRange(location: start, length: offset(range.end) - start)
        return string.replacingCharacters(in: replaced, with: change.text)
    }

    @Test(
        "A sequence of edits leaves the server's copy equal to the buffer",
        arguments: [TextDocumentSyncKind.incremental, .full]
    )
    func editSequence(sync: TextDocumentSyncKind) {
        let head = "<?php\n\nreturn new class {\n    public function up(): void\n    {\n"
        let tail = "    }\n};\n"
        let edits = [
            head + tail,
            head + "        $table->string('name')->after(\n" + tail,
            head + "        $table->string('name')->after('wqdqwdwq');\n" + tail,
            // A line duplicated below itself, the one above it left without its `;`.
            head + "        $table->string('name')->after()\n        $tabqwdle->x();\n        $tabqwdle->x();\n" + tail,
            // Lines removed at the top, accents in both spellings, an emoji.
            "return new class {\n    // café, cafe\u{301} 🚀\n        $tabqwdle->x();\n" + tail,
            "return new class {\n    // cafe\u{301}, café 🚀\n};\n",
            // No final newline: the whole text goes.
            "return new class {\n};",
            "return new class {\n};\n",
            "",
            "x\n",
        ]
        var server = "<?php\n"
        var sent = server
        for text in edits {
            server = apply(LineSplice.change(from: sent, to: text, sync: sync), to: server)
            sent = text
            #expect(server.utf8.elementsEqual(text.utf8))
        }
    }

    @Test("Canonically equivalent lines still count as changed")
    func canonicalEquivalence() {
        let change = LineSplice.change(from: "a\ncafé\nb\n", to: "a\ncafe\u{301}\nb\n", sync: .incremental)
        #expect(change.range?.start.line == 1)
        #expect(change.text == "cafe\u{301}\n")
    }

    @Test("Diagnostics of an older version are stale; unversioned ones are taken as current")
    func staleDiagnostics() {
        let uri = DocumentURI(path: "/p/a.php")
        #expect(PublishDiagnosticsParams(uri: uri, version: 3, diagnostics: []).isStale(sent: 4))
        #expect(!PublishDiagnosticsParams(uri: uri, version: 4, diagnostics: []).isStale(sent: 4))
        #expect(!PublishDiagnosticsParams(uri: uri, version: nil, diagnostics: []).isStale(sent: 4))
    }

    // MARK: - Buffer changes

    private func position(_ line: Int, _ column: Int) -> BufferPosition {
        BufferPosition(line: line, column: column)
    }

    @Test("A change is the stretch between the common start and end")
    func change() throws {
        #expect(BufferChange(from: "abc", to: "abc") == nil)
        let typed = try #require(BufferChange(from: "ab\ncd\n", to: "ab\ncXd\n"))
        #expect(typed == BufferChange(start: position(1, 1), oldEnd: position(1, 1), newEnd: position(1, 2)))
        let newLine = try #require(BufferChange(from: "a\nb\n", to: "a\nb\nb\n"))
        #expect(newLine.oldEnd.line + 1 == newLine.newEnd.line)
        let emoji = try #require(BufferChange(from: "🚀x", to: "🚀yx"))
        #expect(emoji.start == position(0, 2))
    }

    @Test("Ranges after the change move with the text, ranges before it stay")
    func mapAround() throws {
        // A line inserted above line 1.
        let change = try #require(BufferChange(from: "a\nb\nc\n", to: "a\nnew\nb\nc\n"))
        #expect(change.map(position(0, 0)..<position(0, 1)) == position(0, 0)..<position(0, 1))
        #expect(change.map(position(1, 0)..<position(1, 1)) == position(2, 0)..<position(2, 1))
        // A word typed before a squiggle on the same line.
        let typed = try #require(BufferChange(from: "x = $y;\n", to: "x = 1 + $y;\n"))
        #expect(typed.map(position(0, 4)..<position(0, 6)) == position(0, 8)..<position(0, 10))
    }

    @Test("Typing inside a range stretches it; a change that cuts into its edge drops it")
    func mapInside() throws {
        let inside = try #require(BufferChange(from: "$tabqwdle\n", to: "$tabXqwdle\n"))
        #expect(inside.map(position(0, 0)..<position(0, 9)) == position(0, 0)..<position(0, 10))
        let shrunk = try #require(BufferChange(from: "$tabqwdle->x\n", to: "$tab->x\n"))
        #expect(shrunk.map(position(0, 0)..<position(0, 9)) == position(0, 0)..<position(0, 4))
        #expect(shrunk.map(position(0, 6)..<position(0, 12)) == nil)
        let deleted = try #require(BufferChange(from: "a $bad b\n", to: "a  b\n"))
        #expect(deleted.map(position(0, 2)..<position(0, 6)) == nil)
    }

    @Test("Text typed right at a range's start lands before it, at its end after it")
    func mapEdges() throws {
        let atStart = try #require(BufferChange(from: "$y;\n", to: "($y;\n"))
        #expect(atStart.map(position(0, 0)..<position(0, 2)) == position(0, 1)..<position(0, 3))
        let atEnd = try #require(BufferChange(from: "$y;\n", to: "$yz;\n"))
        #expect(atEnd.map(position(0, 0)..<position(0, 2)) == position(0, 0)..<position(0, 2))
    }
}
