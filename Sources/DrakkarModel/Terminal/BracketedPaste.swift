package enum BracketedPaste {
    private static let opening = "\u{1B}[200~"
    private static let closing = "\u{1B}[201~"

    /// Control characters are left out: one could close the paste early and act as a key.
    package static func bytes(of text: String) -> [UInt8] {
        let lines = String.UnicodeScalarView(
            text.replacing("\r\n", with: "\n").unicodeScalars.lazy
                .map { $0 == "\r" ? "\n" : $0 }
                .filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
        )
        return Array((opening + String(lines) + closing).utf8)
    }
}
