import DrakkarCore
import Foundation

/// Colour roles of transcript text; ``TranscriptStyle`` maps them to theme tokens.
nonisolated enum TranscriptInk: Hashable {
    case primary
    case body
    case terminal
    case muted
    /// Tool output: lighter than `muted` so monospaced text stays readable, still below the answer.
    case output
    case faint
    case done
    case error
    /// A task under way, as the agent's terminal marks it.
    case accent
    case link
    /// Code coloured by the syntax highlighter.
    case syntax(SyntaxRole)
}

/// A background behind part of a line.
nonisolated enum TranscriptMark: Hashable {
    case inlineCode
    case addedWord
    case removedWord
}

/// A run of text in one style.
nonisolated struct TranscriptRun: Hashable {
    var text: String
    var ink: TranscriptInk
    var isBold = false
    var isItalic = false
    /// Crossed out, as the agent's terminal shows a completed task.
    var isStruck = false
    /// Underlined, as a tag in a doc comment.
    var isUnderlined = false
    var mark: TranscriptMark?

    /// The run with each tab as four spaces.
    ///
    /// Wrapping counts columns; a tab drawn at the font's tab stops would break that count.
    func expandingTabs() -> Self {
        guard text.utf8.contains(UInt8(ascii: "\t")) else { return self }
        var run = self
        run.text = text.replacingOccurrences(of: "\t", with: "    ")
        return run
    }
}

/// A background across the whole width of a line.
nonisolated enum TranscriptFill: Hashable {
    case added
    case removed
    case code
    case command
}

nonisolated enum TranscriptCut: Hashable {
    case never
    case whileFolded
    case always

    func cuts(expanded: Bool) -> Bool {
        switch self {
        case .never: false
        case .whileFolded: !expanded
        case .always: true
        }
    }
}

/// Space above a line.
nonisolated enum TranscriptGap: Hashable {
    case none
    /// Between tool calls, answers and paragraphs.
    case item
    /// Above a prompt card.
    case prompt
}

/// When a line of a foldable block is shown.
nonisolated enum TranscriptVisibility: Hashable {
    case always
    case collapsed
    case expanded

    func isShown(expanded: Bool) -> Bool {
        switch self {
        case .always: true
        case .collapsed: !expanded
        case .expanded: expanded
        }
    }
}

/// A glyph in the column left of the text: `⏺`, `⎿`.
nonisolated struct TranscriptGutter: Hashable {
    var glyph: String
    var openGlyph: String?
    var ink: TranscriptInk

    static func dot(_ ink: TranscriptInk) -> Self { Self(glyph: "⏺", ink: ink) }
    static let output = Self(glyph: "⎿", ink: .muted)
    static let disclosure = Self(glyph: "▸", openGlyph: "▾", ink: .muted)
    /// A message from another agent or session.
    static let peer = Self(glyph: "›", ink: .muted)
    /// The recap for a user who was away.
    static let recap = Self(glyph: "※", ink: .muted)
}

/// A row of a file diff, drawn in Review's columns.
nonisolated enum TranscriptDiffRow: Hashable {
    /// A line of code: its numbers and sign go left of the text, in columns sized for `numbers`.
    case line(DiffRowLine, numbers: TranscriptDiffNumbers)
    /// Unchanged lines between hunks, which the session does not hold: Review's strip that does not open.
    case fold(DiffFold)

    /// True for an added or removed line.
    var isChange: Bool {
        if case .line(let line, _) = self { line.kind != .context } else { false }
    }
}

/// What the number columns of one diff's rows are sized for.
nonisolated struct TranscriptDiffNumbers: Hashable {
    /// The largest line number in the diff.
    var maxNumber: Int
    /// False for a new file: only the new number column shows.
    var hasOldNumbers: Bool
}

/// One logical line of a block, before wrapping to the width of the view.
nonisolated struct TranscriptLine: Hashable {
    let runs: [TranscriptRun]
    /// Text column, counted in gutter widths from the left edge of the conversation.
    var level: Int
    /// Drawn one gutter width left of the text, on the first visual row only.
    var gutter: TranscriptGutter?
    /// Columns that rows after the first are shifted by: list items, diff code under its number.
    var hanging = 0
    var fill: TranscriptFill?
    var gap: TranscriptGap = .none
    var visibility: TranscriptVisibility = .always
    /// Clicking the line folds or unfolds its block.
    var isToggle = false
    /// Starts a fold by visual rows: while the block is folded, this line and the ones after it, to the end of
    /// the block or its next toggle, show only their first `rowFold` rows at the width of the view.
    var rowFold: Int?
    /// False for code blocks: a line wider than the view scrolls sideways instead of wrapping.
    var wraps = true
    var cut = TranscriptCut.never
    /// Drawn at the right edge of the first row; not part of the text.
    var trailing: TranscriptRun?
    /// The cells of a markdown table held in the text; the layout fits its columns to the view.
    var table: TranscriptTable?
    /// Set on the rows of a file diff, whose text is the code alone.
    var diff: TranscriptDiffRow?
    /// The text of all runs; search and wrapping work on it.
    let text: String

    init(
        _ runs: [TranscriptRun],
        level: Int,
        gutter: TranscriptGutter? = nil,
        hanging: Int = 0,
        fill: TranscriptFill? = nil,
        gap: TranscriptGap = .none,
        visibility: TranscriptVisibility = .always,
        isToggle: Bool = false,
        rowFold: Int? = nil,
        wraps: Bool = true,
        cut: TranscriptCut = .never,
        table: TranscriptTable? = nil
    ) {
        self.runs = runs.map { $0.expandingTabs() }
        self.level = level
        self.gutter = gutter
        self.hanging = hanging
        self.fill = fill
        self.gap = gap
        self.visibility = visibility
        self.isToggle = isToggle
        self.rowFold = rowFold
        self.wraps = wraps
        self.cut = cut
        self.table = table
        text = self.runs.map(\.text).joined()
    }

    /// Fold labels are controls, not content, so search, selection and copying skip them.
    var isSearchable: Bool { !isToggle || visibility == .always }

    /// A title that is always cut stands whole under itself: its text would be found twice.
    var isSearched: Bool { isSearchable && cut != .always }
}

/// The lines of one transcript item.
nonisolated struct TranscriptBlockContent: Hashable {
    enum Kind: Hashable {
        /// A prompt card; `time` is shown at its right edge.
        case prompt(time: String?)
        case plain
    }

    var kind: Kind
    var lines: [TranscriptLine]

    /// True when a click folds or unfolds something: lines of the block or the steps under it.
    var isFoldable: Bool {
        lines.contains { $0.isToggle || $0.visibility != .always || $0.rowFold != nil }
    }

    /// The fold by visual rows: its first line and the rows it keeps while folded.
    var rowFold: (line: Int, keep: Int)? {
        guard let line = lines.firstIndex(where: { $0.rowFold != nil }), let keep = lines[line].rowFold else {
            return nil
        }
        return (line, keep)
    }

    var rowFoldLines: Range<Int>? {
        rowFold.map { fold in fold.line..<(lines[fold.line...].firstIndex(where: \.isToggle) ?? lines.count) }
    }
}
