import DrakkarCore
import Testing

@testable import DrakkarState

struct DiagnosticsPlacementTests {
    private static let head = "<?php\n    {\n"

    private func undefined(line: Int) -> LSPDiagnostic {
        LSPDiagnostic(
            range: LSPRange(start: LSPPosition(line: line, character: 8), end: LSPPosition(line: line, character: 17)),
            severity: .error,
            message: "Undefined variable '$tabqwdle'."
        )
    }

    private func placed(_ items: [LSPDiagnostic], server: String, buffer: String) -> [EditorDiagnostic] {
        FileLanguageServers.diagnostics(
            FileLanguageServers.diagnostics(items, in: server, encoding: .utf16),
            from: server,
            to: buffer
        )
    }

    @Test("Diagnostics for text the editor has since changed land on the lines they were found on")
    func staleText() {
        let server = Self.head + "        $tabqwdle->x();\n    }\n"
        // Typed after the server's copy: a line above, so the flagged line is now line 3.
        let buffer = Self.head + "        $table->after()\n        $tabqwdle->x();\n    }\n"
        let placed = placed([undefined(line: 2)], server: server, buffer: buffer)
        #expect(placed.map(\.start) == [BufferPosition(line: 3, column: 8)])
        #expect(placed.map(\.end) == [BufferPosition(line: 3, column: 17)])
    }

    @Test("Diagnostics for the text the editor shows are placed as they are")
    func currentText() {
        let text = Self.head + "        $tabqwdle->x();\n"
        let placed = placed([undefined(line: 2)], server: text, buffer: text)
        #expect(placed.map(\.start) == [BufferPosition(line: 2, column: 8)])
    }

    @Test("Squiggles follow edits until fresh diagnostics come; one an edit cut into goes")
    func followEdits() {
        let first = "        $tabqwdle->x();\n"
        let second = "        $tabqwdle->y();\n"
        let text = Self.head + first + second
        let items = FileLanguageServers.diagnostics(
            [undefined(line: 2), undefined(line: 3)],
            in: text,
            encoding: .utf16
        )
        // The first flagged line duplicated: the copy is new and has no squiggle yet.
        let duplicated = Self.head + first + first + second
        let moved = FileLanguageServers.diagnostics(items, from: text, to: duplicated)
        #expect(moved.map(\.start.line) == [2, 4])
        // A name typed into stretches its squiggle; one cut into loses it.
        let typed = Self.head + "        $tabqXwdle->x();\n" + first + second
        let stretched = FileLanguageServers.diagnostics(moved, from: duplicated, to: typed)
        #expect(stretched.map(\.end) == [BufferPosition(line: 2, column: 18), BufferPosition(line: 4, column: 17)])
        let cut = typed.replacingOccurrences(of: "qwdle->y", with: "Q")
        let left = FileLanguageServers.diagnostics(stretched, from: typed, to: cut)
        #expect(left.map(\.start.line) == [2])
    }

    @Test("A hint stays only with a tag, which it keeps; other diagnostics keep theirs")
    func hints() {
        let text = "<?php\nuse Foo\\Unused;\n$x = oldHelper();\n"
        func diagnostic(line: Int, _ severity: LSPDiagnostic.Severity, _ tags: [LSPDiagnostic.Tag]?) -> LSPDiagnostic {
            var item = LSPDiagnostic(
                range: LSPRange(
                    start: LSPPosition(line: line, character: 0),
                    end: LSPPosition(line: line, character: 3)
                ),
                severity: severity,
                message: "\(severity) \(tags ?? [])"
            )
            item.tags = tags
            return item
        }
        let placed = FileLanguageServers.diagnostics(
            [
                diagnostic(line: 1, .hint, [.unnecessary]),
                diagnostic(line: 2, .hint, [.deprecated]),
                diagnostic(line: 2, .hint, nil),
                diagnostic(line: 2, .hint, []),
                diagnostic(line: 2, .warning, [.deprecated]),
                diagnostic(line: 2, .error, nil),
            ],
            in: text,
            encoding: .utf16
        )
        #expect(placed.map(\.severity) == [.hint, .hint, .warning, .error])
        #expect(placed.map(\.tags) == [[.unnecessary], [.deprecated], [.deprecated], []])
        #expect(placed.first?.start == BufferPosition(line: 1, column: 0))
    }
}
