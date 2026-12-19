extension StringProtocol {
    /// Whether the texts differ only in case, as Foundation's `caseInsensitiveCompare` finds them: `Straße` and
    /// `STRASSE` do, `ı` and `I` do not.
    package func equalsIgnoringCase(_ other: some StringProtocol) -> Bool {
        caseless(self) == caseless(other)
    }

    /// Whether the text comes before `other` with case folded as ``equalsIgnoringCase(_:)`` folds it, scalar by
    /// scalar; unlike `localizedCaseInsensitiveCompare` it knows no locale's collation.
    package func precedesIgnoringCase(_ other: some StringProtocol) -> Bool {
        caseless(self).unicodeScalars.lexicographicallyPrecedes(caseless(other).unicodeScalars)
    }
}

/// `text` with each scalar folded as Foundation folds it: to the lowercase of its uppercase of its lowercase,
/// which folds `ß` to `ss` and `ς` to `σ`.
///
/// Foundation leaves as they are the scalars beyond the Basic Multilingual Plane, the dotless `ı`, and the old
/// Cyrillic letter shapes U+1C80 to U+1C88.
private func caseless(_ text: some StringProtocol) -> String {
    var folded = ""
    for scalar in text.unicodeScalars {
        if scalar.value > 0xFFFF || scalar == "\u{131}" || (0x1C80...0x1C88).contains(scalar.value) {
            folded.unicodeScalars.append(scalar)
        } else {
            folded += String(scalar).lowercased().uppercased().lowercased()
        }
    }
    return folded
}
