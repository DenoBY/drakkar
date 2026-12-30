/// The name a file pasted into a session's terminal gets on the host, from the one the client gave.
package enum PastedFileName {
    /// The most characters the name keeps, its extension's included.
    static let limit = 100

    private static let mostBytesOfAFileSystem = 255
    private static let bytesOfATemporaryName = 55
    private static let mostBytes = mostBytesOfAFileSystem - bytesOfATemporaryName

    /// The name of a file the client gave none for.
    static let fallback = "paste"

    /// Makes a name of one word: a path a client pastes needs no quoting.
    ///
    /// Letters, digits, `.`, `_`, `-` and `+` stay, of any script; the rest becomes `_`. Leading dots go, so the
    /// file is neither hidden nor `..`, and a long name is cut before its extension.
    ///
    /// - Parameter name: The name the client gave, such as `Screenshot 2026-11-09 at 10.00.png`.
    /// - Returns: The name on the host, such as `Screenshot_2026-11-09_at_10.00.png`.
    package static func clean(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? ""
        let cleaned = String(last.map { isKept($0) ? $0 : "_" }.drop { $0 == "." })
        guard !cleaned.isEmpty else { return fallback }
        guard cleaned.count > limit || cleaned.utf8.count > mostBytes else { return cleaned }
        let suffix = cleaned.lastIndex(of: ".").map { cleaned[$0...] } ?? ""
        let kept = suffix.utf8.count < limit / 2 ? suffix : ""
        var stem = cleaned.dropLast(kept.count).prefix(limit - kept.count)
        while stem.utf8.count + kept.utf8.count > mostBytes { stem.removeLast() }
        return String(stem + kept)
    }

    private static func isKept(_ character: Character) -> Bool {
        if character == "." || character == "_" || character == "-" || character == "+" { return true }
        // Some letters of India join what follows them into one character, a space or a slash too.
        return (character.isLetter || character.isNumber) && character.unicodeScalars.allSatisfy(isOfAWord)
    }

    private static func isOfAWord(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: scalar.properties.isAlphabetic || scalar.properties.numericType != nil
        }
    }
}
