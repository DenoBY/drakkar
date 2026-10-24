import Foundation

/// What a piece of code is, as far as colouring goes; plain text has no role.
///
/// The roles are exactly the `syntax-*` tokens of the design system.
package enum SyntaxRole: Sendable, Hashable, CaseIterable {
    /// Keywords, built-in types and constants (`def`, `None`, `str`).
    case keyword
    /// A function name where it is defined.
    case function
    case string
    case number
    /// `self`, `this`, `$this`.
    case selfReference
    /// A named argument in a call: `version=` in Python.
    case parameter
    /// Dunder names such as `__init__`, PHP magic methods.
    case magic
    case comment

    /// The design-system colour of the role.
    package var color: RGBA {
        switch self {
        case .keyword: DesignTokens.Color.syntaxKeyword
        case .function: DesignTokens.Color.syntaxFunction
        case .string: DesignTokens.Color.syntaxString
        case .number: DesignTokens.Color.syntaxNumber
        case .selfReference: DesignTokens.Color.syntaxSelf
        case .parameter: DesignTokens.Color.syntaxParam
        case .magic: DesignTokens.Color.syntaxMagic
        case .comment: DesignTokens.Color.syntaxComment
        }
    }
}

/// A coloured span of a text.
package struct SyntaxToken: Sendable, Hashable {
    /// UTF-16 range in the whole text, as `NSString` and `NSTextStorage` count.
    package var range: Range<Int>
    package var role: SyntaxRole

    package init(range: Range<Int>, role: SyntaxRole) {
        self.range = range
        self.role = role
    }
}
