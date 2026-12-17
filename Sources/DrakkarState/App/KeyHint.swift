/// A key and what it does, as a key hint line shows it: `⌘↵ apply`.
package struct KeyHint: Equatable, Sendable {
    /// What stands between two hints of a line.
    package static let separator = " · "

    package var keys: String
    package var action: String

    package init(_ keys: String, _ action: String) {
        self.keys = keys
        self.action = action
    }

    /// The line `hints` make: `⌘↵ apply · Esc cancel`; a hint without keys reads as its action alone.
    package static func line(_ hints: [KeyHint]) -> String {
        hints.map { $0.keys.isEmpty ? $0.action : "\($0.keys) \($0.action)" }.joined(separator: separator)
    }
}
