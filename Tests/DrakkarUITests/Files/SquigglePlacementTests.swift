import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Squiggle placement")
struct SquigglePlacementTests {
    private static let head = """
        <?php

        return new class extends Migration
        {
            public function up(): void
            {
                Schema::create('users', function (Blueprint $table) {
                    $table->bigIncrements('id');

        """
    private static let tail = """

                    $table->string('email')->unique();
                    $table->timestamp('email_verified_at')->nullable();
                });
            }
        };

        """
    private static let before = head + "            $table->string('name')" + tail
    /// `->after()` typed without a `;`: intelephense flags the next token, `$table` on line 10.
    private static let after = head + "            $table->string('name')->after()" + tail
    private static let flaggedLine = 9
    /// What intelephense sends for `after`: line 9, characters 12–18.
    private static let flagged =
        BufferPosition(line: flaggedLine, column: 12)..<BufferPosition(line: flaggedLine, column: 18)

    private func text(_ string: String, _ range: NSRange) -> String {
        (string as NSString).substring(with: range)
    }

    @Test("Typing on the line above leaves the diagnostic's line and column, but not its offset")
    func editAbove() throws {
        let change = try #require(BufferChange(from: Self.before, to: Self.after))
        #expect(change.map(Self.flagged) == Self.flagged)
        let placedBefore = EditorPane.squiggleRange(
            from: Self.flagged.lowerBound,
            to: Self.flagged.upperBound,
            in: LineIndex(Self.before)
        )
        #expect(text(Self.before, placedBefore) == "$table")
        // The offset kept from before the edit lands in the indentation of the flagged line:
        // the squiggle must be placed again after every edit.
        #expect(text(Self.after, placedBefore) == String(repeating: " ", count: 6))
        let placedAfter = EditorPane.squiggleRange(
            from: Self.flagged.lowerBound,
            to: Self.flagged.upperBound,
            in: LineIndex(Self.after)
        )
        #expect(text(Self.after, placedAfter) == "$table")
    }

    @Test("An empty range at the end of a line is drawn right after its last glyph, on that line")
    func emptyAtLineEnd() throws {
        let lines = LineIndex(Self.after)
        let column = "            $table->string('name')->after()".utf16.count
        let lineEnd = BufferPosition(line: Self.flaggedLine - 1, column: column)
        let range = EditorPane.squiggleRange(from: lineEnd, to: lineEnd, in: lines)
        #expect(range.length == 1)
        #expect(text(Self.after, range) == "\n")
        let view = CodeTextView.make()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.string = Self.after
        if let layout = view.textLayoutManager, let content = layout.textContentManager {
            layout.ensureLayout(for: content.documentRange)
        }
        let rects = view.rects(for: range)
        let lastGlyph = try #require(view.rects(for: NSRange(location: range.location - 1, length: 1)).first)
        #expect(rects.count == 1)
        let rect = try #require(rects.first)
        #expect(rect.minY == lastGlyph.minY)
        #expect(abs(rect.minX - lastGlyph.maxX) < 1)
    }
}
