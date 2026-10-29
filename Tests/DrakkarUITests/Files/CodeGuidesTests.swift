import Testing

@testable import DrakkarUI

/// Guide columns of each line of `text`, with tabs every four columns.
private func guides(_ text: String, unit: Int = 4) -> [[Int]] {
    let indents = text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { CodeGuides.indent(of: $0.utf16, tabColumns: 4) }
    return CodeGuides.columns(indents: indents, unit: unit)
}

@Suite("Code guides")
struct CodeGuidesTests {
    @Test("A PHP class: guides from the first level through blank lines, none at column 0")
    func phpClass() {
        let text = """
            <?php

            class JobUtils
            {
                private const LIMIT_REASONS = [
                    ServiceApiException::ERROR_VARIANT_LIMIT_REACHED => 'variants-daily',
                ];

                public static function serviceClass($shopOrType)
                {
                    $type = $shopOrType;

                    return match ($type) {
                        Shop::TYPE_SHOPIFY => ShopifyService::class,
                        default => null,
                    };
                }
            }

            """
        #expect(
            guides(text) == [
                [], [], [], [],
                [], [4], [],
                [],
                [], [], [4],
                [4],
                [4], [4, 8], [4, 8], [4],
                [], [], [],
            ]
        )
    }

    @Test("A blank line takes the shallower of its neighbours; one at either end has none")
    func blankLines() {
        #expect(guides("\n        a\n\n    b\n\n") == [[], [4], [], [], [], []])
        #expect(guides("        a\n  \n        b") == [[4], [4], [4]])
    }

    @Test("Tabs run to the next stop, and a tab-indented file steps by a tab")
    func tabs() {
        #expect(CodeGuides.indent(of: "\t\tx".utf16, tabColumns: 4) == 8)
        #expect(CodeGuides.indent(of: "  \tx".utf16, tabColumns: 4) == 4)
        #expect(guides("f {\n\tif {\n\t\tx\n\n\t\ty\n\t}\n}") == [[], [], [4], [4], [4], [], []])
    }

    @Test("Two-space files step by two")
    func twoSpaces() {
        #expect(guides("a:\n  b:\n    c:\n      d", unit: 2) == [[], [], [2], [2, 4]])
    }

    @Test("A doc comment's stars one column in add no guide; other uneven indents pass their levels")
    func unevenIndent() {
        #expect(guides("    /**\n     * Text.\n     */\n    fn()") == [[], [], [], []])
        #expect(guides("        call(a,\n             b)") == [[4], [4, 8]])
    }

    @Test("Whitespace-only and empty lines are blank, a CR ends a line")
    func blankIndent() {
        #expect(CodeGuides.indent(of: "    ".utf16, tabColumns: 4) == nil)
        #expect(CodeGuides.indent(of: "".utf16, tabColumns: 4) == nil)
        #expect(CodeGuides.indent(of: "  \r\n".utf16, tabColumns: 4) == nil)
        #expect(CodeGuides.indent(of: "  x".utf16, tabColumns: 4) == 2)
    }
}
