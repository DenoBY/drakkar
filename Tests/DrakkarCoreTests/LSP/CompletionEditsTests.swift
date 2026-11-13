import DrakkarCore
import DrakkarModel
import Testing

struct CompletionEditsTests {
    private func range(_ line: Int, _ start: Int, _ end: Int) -> JSONValue {
        [
            "start": ["line": .number(Double(line)), "character": .number(Double(start))],
            "end": ["line": .number(Double(line)), "character": .number(Double(end))],
        ]
    }

    @Test("Text typed after the request is replaced together with the word")
    func typedSinceRequest() throws {
        let item = try #require(
            CompletionItem(json: ["label": "getName", "textEdit": ["newText": "getName", "range": range(0, 4, 6)]])
        )
        let insertion = item.insertion(
            current: CaretLine(text: "obj.getN", caret: 8),
            asked: CaretLine(text: "obj.ge", caret: 6),
            encoding: .utf16,
            indentUnit: "    "
        )
        #expect(insertion.start == 4)
        #expect(insertion.end == 8)
        #expect(insertion.text == "getName")
    }

    @Test("The rest of the word is overwritten only when the insertion ends with it")
    func replaceTail() throws {
        let edit: JSONValue = ["newText": "getName", "insert": range(0, 0, 3), "replace": range(0, 0, 7)]
        let item = try #require(CompletionItem(json: ["label": "getName", "textEdit": edit]))
        let matching = item.insertion(
            current: CaretLine(text: "getName", caret: 3),
            asked: CaretLine(text: "getName", caret: 3),
            encoding: .utf16,
            indentUnit: "\t"
        )
        #expect(matching.end == 7)
        let other = item.insertion(
            current: CaretLine(text: "getXyzw", caret: 3),
            asked: CaretLine(text: "getXyzw", caret: 3),
            encoding: .utf16,
            indentUnit: "\t"
        )
        #expect(other.end == 3)
    }

    @Test("Call parentheses are dropped when they already follow the caret")
    func callParentheses() throws {
        let item = try #require(
            CompletionItem(json: ["label": "is_dir", "insertText": "is_dir($1)", "insertTextFormat": 2])
        )
        let insertion = item.insertion(
            current: CaretLine(text: "p.is('/p')", caret: 4),
            asked: CaretLine(text: "p.is('/p')", caret: 4),
            encoding: .utf16,
            indentUnit: "    "
        )
        #expect(insertion.text == "is_dir")
        #expect(insertion.stops.isEmpty)
    }

    @Test("A snippet is expanded and its tab stops placed in the buffer")
    func snippetPlaces() throws {
        let item = try #require(
            CompletionItem(json: ["label": "open", "insertText": "open(${1:path})$0", "insertTextFormat": 2])
        )
        let insertion = item.insertion(
            current: CaretLine(text: "  op", caret: 4),
            asked: CaretLine(text: "  op", caret: 4),
            encoding: .utf16,
            indentUnit: "    "
        )
        #expect(insertion.start == 2)
        #expect(insertion.text == "open(path)")
        let places = insertion.tabStopPlaces(insertedAt: BufferPosition(line: 5, column: 2))
        #expect(places == [BufferSpan(line: 5, columns: 7..<11), BufferSpan(line: 5, columns: 12..<12)])
    }

    @Test("Multi-line insertions follow the line's indentation")
    func reindent() throws {
        let item = try #require(CompletionItem(json: ["label": "if", "insertText": "if x:\n\tpass"]))
        let insertion = item.insertion(
            current: CaretLine(text: "    i", caret: 5),
            asked: CaretLine(text: "    i", caret: 5),
            encoding: .utf16,
            indentUnit: "    "
        )
        #expect(insertion.text == "if x:\n        pass")
    }

    @Test("Auto-import edits are converted and edits overlapping the main one dropped")
    func additionalEdits() throws {
        let item = try #require(
            CompletionItem(json: [
                "label": "Path",
                "additionalTextEdits": [
                    ["range": range(0, 0, 0), "newText": "from pathlib import Path\n"],
                    ["range": range(3, 2, 6), "newText": "bad"],
                ],
            ])
        )
        let lines = ["import os", "", "x = 1", "y = Pa"]
        let edits = item.additionalBufferEdits(lines: lines, encoding: .utf16, mainLine: 3, mainColumns: 4..<6)
        #expect(
            edits == [
                BufferEdit(
                    start: BufferPosition(line: 0, column: 0),
                    end: BufferPosition(line: 0, column: 0),
                    text: "from pathlib import Path\n"
                )
            ]
        )
    }

    @Test("A position moves down by the lines inserted above it")
    func shift() {
        let edit = BufferEdit(
            start: BufferPosition(line: 0, column: 0),
            end: BufferPosition(line: 0, column: 0),
            text: "import a\n"
        )
        #expect(
            BufferEdit.shift(BufferPosition(line: 3, column: 5), through: [edit]) == BufferPosition(line: 4, column: 5)
        )
        let sameLine = BufferEdit(
            start: BufferPosition(line: 3, column: 0),
            end: BufferPosition(line: 3, column: 2),
            text: "abcd"
        )
        #expect(
            BufferEdit.shift(BufferPosition(line: 3, column: 5), through: [sameLine])
                == BufferPosition(line: 3, column: 7)
        )
    }

    @Test("Signature help marks the active parameter by offsets or by name")
    func signatureHint() throws {
        let byOffsets: JSONValue = [
            "signatures": [["label": "open(path, mode)", "parameters": [["label": [5, 9]], ["label": [11, 15]]]]],
            "activeParameter": 1,
        ]
        #expect(SignatureHint(result: byOffsets)?.activeParameter == 11..<15)
        let byName: JSONValue = [
            "signatures": [
                ["label": "x(x, y)", "parameters": [["label": "x"], ["label": "y"]], "activeParameter": 0]
            ],
            "activeParameter": 1,
        ]
        let hint = try #require(SignatureHint(result: byName))
        #expect(hint.activeParameter == 2..<3)
        #expect(SignatureHint(result: ["signatures": []]) == nil)
    }
}
