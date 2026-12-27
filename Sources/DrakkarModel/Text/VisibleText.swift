/// Text the user approves by what it shows.
package enum VisibleText {
    /// `text` with a sign in place of each control character, which drawn as it is would hide itself or its neighbours.
    package static func of(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { sign(of: $0) != nil }) else { return text }
        var shown = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { shown.append(sign(of: scalar) ?? scalar) }
        return String(shown)
    }

    private static func sign(of scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar.value {
        case 0x09, 0x0A: nil
        case 0..<0x20: Unicode.Scalar(0x2400 + scalar.value)
        case 0x7F: "\u{2421}"
        case 0x80...0x9F, 0x202A...0x202E, 0x2066...0x2069: "\u{FFFD}"
        default: nil
        }
    }
}
