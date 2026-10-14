import Foundation

/// The ⌘-hover link of the editor, as in VS Code: while ⌘ is held over an
/// identifier whose definition the language server knows, the identifier reads as a link.
///
/// A pure state machine: the editor reports ⌘, the word under the mouse and the server's answers,
/// and carries out the returned ``Action``. Answers are kept per word until the text changes.
package struct DefinitionLink: Sendable {
    /// A question to the server about one word; answers to any other request are stale.
    package struct Request: Sendable, Hashable {
        /// UTF-16 range of the identifier in the text.
        package var word: Range<Int>
        package var id: Int
    }

    /// What the editor does after an event.
    package enum Action: Sendable, Hashable {
        case none
        /// Wait a moment, then ask the server about the word; the previous request is cancelled.
        case request(Request)
        /// Drop the request in flight.
        case cancel
    }

    package private(set) var isCommandDown = false
    /// The identifier under the mouse, whether ⌘ is held or not.
    package private(set) var hovered: Range<Int>?
    package private(set) var pending: Request?
    private var answers: [Range<Int>: Bool] = [:]
    private var nextID = 0

    package init() {}

    /// The range to draw as a link: ⌘ is held over a word the server has a target for.
    package var link: Range<Int>? {
        guard isCommandDown, let hovered, answers[hovered] == true else { return nil }
        return hovered
    }

    /// The server's answer for a word, if it has given one for the current text.
    package func answer(for word: Range<Int>) -> Bool? {
        answers[word]
    }

    /// ⌘ was pressed or released.
    package mutating func commandChanged(isDown: Bool) -> Action {
        isCommandDown = isDown
        return settle()
    }

    /// The mouse moved: the identifier under it, `nil` off any identifier or off the view.
    package mutating func hover(_ word: Range<Int>?, isCommandDown: Bool) -> Action {
        hovered = word
        self.isCommandDown = isCommandDown
        return settle()
    }

    /// The server answered; answers to a request that is no longer pending are ignored.
    /// - Returns: True when the link changed.
    @discardableResult
    package mutating func answered(_ request: Request, hasTarget: Bool) -> Bool {
        guard request == pending else { return false }
        let before = link
        pending = nil
        answers[request.word] = hasTarget
        return link != before
    }

    /// The text changed: ranges and answers no longer hold.
    package mutating func textChanged() -> Action {
        answers = [:]
        hovered = nil
        return settle()
    }

    /// Asks about the hovered word when ⌘ is held and its answer is unknown; cancels otherwise.
    private mutating func settle() -> Action {
        if isCommandDown, let hovered, answers[hovered] == nil {
            if pending?.word == hovered { return .none }
            nextID += 1
            let request = Request(word: hovered, id: nextID)
            pending = request
            return .request(request)
        }
        guard pending != nil else { return .none }
        pending = nil
        return .cancel
    }

    // MARK: - Words

    /// The identifier around a UTF-16 offset: letters, digits, `_` and `$`, not starting with a digit.
    /// - Parameters:
    ///   - offset: The character under the mouse.
    ///   - text: The editor's text.
    /// - Returns: The identifier's range, `nil` on anything else (spaces, punctuation, numbers).
    package static func identifier(at offset: Int, in text: NSString) -> Range<Int>? {
        guard offset >= 0, offset < text.length, isWordUnit(text.character(at: offset)) else { return nil }
        var start = offset
        while start > 0, isWordUnit(text.character(at: start - 1)) { start -= 1 }
        var end = offset + 1
        while end < text.length, isWordUnit(text.character(at: end)) { end += 1 }
        guard let first = UnicodeScalar(text.character(at: start)),
            !CharacterSet.decimalDigits.contains(first)
        else { return nil }
        return start..<end
    }

    private static func isWordUnit(_ unit: unichar) -> Bool {
        if unit == 0x5F || unit == 0x24 { return true }
        // Surrogate halves belong to letters outside the BMP, which identifiers rarely hold: they
        // end the word rather than guess.
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }
}
