#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct PlainLine: Sendable, Hashable {
    private static let mostCharacters = 64
    /// One character may carry any number of marks.
    private static let mostBytes = 256

    package let text: String

    package init(_ text: String) {
        let start = String(String.UnicodeScalarView(text.unicodeScalars.prefix(Self.mostBytes * 4)))
        let words = start.split { $0.isNewline || $0.isWhitespace }.joined(separator: " ")
        var line = String(VisibleText.of(words).prefix(Self.mostCharacters))
        while line.utf8.count > Self.mostBytes { line.removeLast() }
        self.text = line
    }
}

extension PlainLine: Codable {
    package init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}
