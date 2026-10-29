import AppKit
import DrakkarCore
import DrakkarState

/// A diagnostic as the code view shows it: a squiggle, faded or struck-through text, and its
/// message in the tooltip over the text.
struct CodeMark: Equatable {
    var range: NSRange
    /// The squiggle's colour; `nil` draws none, as for a hint.
    var squiggle: NSColor?
    /// Unused code: its text is faded over the syntax colours.
    var isUnnecessary: Bool
    /// Its text is struck through in its own colour.
    var isDeprecated: Bool
    var message: String

    init(range: NSRange, squiggle: NSColor?, isUnnecessary: Bool, isDeprecated: Bool, message: String) {
        self.range = range
        self.squiggle = squiggle
        self.isUnnecessary = isUnnecessary
        self.isDeprecated = isDeprecated
        self.message = message
    }

    /// The mark of `diagnostic`, placed by the lines of the text the view shows.
    ///
    /// Deprecated code is only struck through: a squiggle under every call of an old
    /// API would read as a problem to fix now. An error keeps its squiggle, deprecated or not.
    init(_ diagnostic: EditorDiagnostic, in lines: LineIndex) {
        let isDeprecated = diagnostic.tags.contains(.deprecated)
        let squiggle: RGBA? =
            switch diagnostic.severity {
            case .error: Theme.Color.statusError
            case .warning where !isDeprecated: Theme.Color.statusWaiting
            case .information where !isDeprecated: Theme.Color.statusWorking
            case .warning, .information, .hint: nil
            }
        self.init(
            range: EditorPane.squiggleRange(from: diagnostic.start, to: diagnostic.end, in: lines),
            squiggle: squiggle?.nsColor,
            isUnnecessary: diagnostic.tags.contains(.unnecessary),
            isDeprecated: isDeprecated,
            message: diagnostic.message
        )
    }

    /// The tooltip over a character: the messages of the marks on it, one a line, in their order.
    /// - Returns: `nil` off the text or when no mark is on the character.
    static func toolTip(at offset: Int?, in marks: [CodeMark]) -> String? {
        guard let offset else { return nil }
        let messages = marks.filter { NSLocationInRange(offset, $0.range) }.map(\.message)
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
}
