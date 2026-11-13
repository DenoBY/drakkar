/// The name a file pasted into a session's terminal gets on the host, from the one the client gave.
package enum PastedFileName {
    /// The most characters the name keeps, its extension's included.
    static let limit = 100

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
        var cleaned = String(last.map { isKept($0) ? $0 : "_" }.drop { $0 == "." })
        guard !cleaned.isEmpty else { return fallback }
        if cleaned.count > limit {
            let dot = cleaned.lastIndex(of: ".")
            let suffix = dot.map { String(cleaned[$0...]) } ?? ""
            let kept = suffix.count < limit / 2 ? suffix : ""
            cleaned = String(cleaned.prefix(limit - kept.count)) + kept
        }
        return cleaned
    }

    private static func isKept(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber { return true }
        return character == "." || character == "_" || character == "-" || character == "+"
    }
}
