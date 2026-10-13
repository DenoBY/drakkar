import AppKit

/// What a piece of code is, for its colour (the `syntax-*` tokens).
package enum SyntaxRole: Sendable, Hashable {
    case keyword
    /// A function name where it is defined.
    case function
    case string
    case number
    /// `self` or `this`.
    case selfReference
    /// A named argument.
    case parameter
    /// A dunder method such as `__init__`.
    case magic
    case comment

    var color: NSColor {
        switch self {
        case .keyword: Theme.Color.syntaxKeyword.nsColor
        case .function: Theme.Color.syntaxFunction.nsColor
        case .string: Theme.Color.syntaxString.nsColor
        case .number: Theme.Color.syntaxNumber.nsColor
        case .selfReference: Theme.Color.syntaxSelf.nsColor
        case .parameter: Theme.Color.syntaxParam.nsColor
        case .magic: Theme.Color.syntaxMagic.nsColor
        case .comment: Theme.Color.syntaxComment.nsColor
        }
    }
}

/// A coloured piece of a line.
package struct SyntaxSpan: Sendable, Hashable {
    /// UTF-16 offsets in the line.
    package var range: Range<Int>
    package var role: SyntaxRole

    package init(range: Range<Int>, role: SyntaxRole) {
        self.range = range
        self.role = role
    }
}

/// Colours code in diffs; the engine behind it is chosen in task A6.
///
/// ``DiffView`` asks only for the lines it draws, so a highlighter may be called for any
/// line in any order and should cache what it needs across lines.
package protocol SyntaxHighlighter: AnyObject {
    /// Returns the coloured spans of one line.
    ///
    /// - Parameter line: The line text without its terminator.
    /// - Returns: Spans in UTF-16 offsets; text outside them uses the code colour.
    func spans(in line: String) -> [SyntaxSpan]
}

/// Leaves code in the plain code colour.
package final class PlainSyntaxHighlighter: SyntaxHighlighter {
    package init() {}

    package func spans(in line: String) -> [SyntaxSpan] { [] }
}
