import DrakkarCore
import Foundation
import Testing

struct DeclarationNamesTests {
    /// The file of a probe of intelephense, with the ranges it marked.
    private static let text = """
        <?php
        namespace App;

        use Foo\\Bar;
        use Some\\Other\\Unused;

        /** @deprecated use newHelper() */
        function oldHelper(): int { return 1; }

        class Svc
        {
            public const LOCK_NOWAIT = 4;
            public const PUBLIC_ONE = 1;
            private const PRIV_UNUSED = 2;

            private int $neverRead = 0;
            private int $writeOnly = 0;

            /** @deprecated since 2.0 */
            public function oldMethod(): void {}

            private function neverCalled(): void {}

            public function run(int $unusedParam, int $used): int
            {
                $unusedLocal = 42;
                $this->writeOnly = 5;
                $this->oldMethod();
                $x = oldHelper();
                return $used + $x;
            }
        }
        """

    /// A diagnostic over columns `start..<end` of zero-based `line`.
    private static func mark(_ line: Int, _ start: Int, _ end: Int, _ tag: LSPDiagnostic.Tag) -> LSPDiagnostic {
        var mark = LSPDiagnostic(
            range: LSPRange(
                start: LSPPosition(line: line, character: start),
                end: LSPPosition(line: line, character: end)
            ),
            severity: .hint,
            message: ""
        )
        mark.tags = [tag]
        return mark
    }

    /// The text each diagnostic covers.
    private static func covered(_ diagnostics: [LSPDiagnostic]) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return diagnostics.map { item in
            let line = lines[item.range.start.line] as NSString
            let start = item.range.start.character
            return line.substring(with: NSRange(location: start, length: item.range.end.character - start))
        }
    }

    @Test("An unused mark over a whole declaration or parameter narrows to its name; a name, a use line and deprecated stay")
    func narrowsToName() {
        let marks = [
            Self.mark(27, 15, 24, .deprecated),
            Self.mark(23, 24, 40, .unnecessary),
            Self.mark(25, 8, 20, .unnecessary),
            Self.mark(3, 0, 12, .unnecessary),
            Self.mark(13, 4, 34, .unnecessary),
            Self.mark(15, 4, 31, .unnecessary),
            Self.mark(16, 4, 31, .unnecessary),
            Self.mark(21, 4, 40, .unnecessary),
        ]
        #expect(
            Self.covered(marks) == [
                "oldMethod", "int $unusedParam", "$unusedLocal", "use Foo\\Bar;", "private const PRIV_UNUSED = 2;",
                "private int $neverRead = 0;", "private int $writeOnly = 0;", "private function neverCalled(): void",
            ]
        )
        let narrowed = DeclarationNames.narrowingUnused(marks, text: Self.text, path: "/p/Svc.php", encoding: .utf16)
        #expect(
            Self.covered(narrowed) == [
                "oldMethod", "$unusedParam", "$unusedLocal", "use Foo\\Bar;", "PRIV_UNUSED", "$neverRead",
                "$writeOnly", "neverCalled",
            ]
        )
        #expect(narrowed.map(\.tags) == marks.map(\.tags))
    }
}
