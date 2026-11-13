/// A set of Unicode scalars that text is trimmed by or checked against, as Foundation's `CharacterSet` of the
/// same name holds them; FoundationEssentials has no `CharacterSet`.
package struct ScalarSet: Sendable {
    private let test: @Sendable (Unicode.Scalar) -> Bool

    /// The scalars `test` holds true for.
    package init(_ test: @escaping @Sendable (Unicode.Scalar) -> Bool) {
        self.test = test
    }

    /// The scalars of `characters`.
    package init(charactersIn characters: String) {
        let scalars = Set(characters.unicodeScalars)
        test = { scalars.contains($0) }
    }

    /// Tab, the space separators of Unicode category Zs, and the zero width space U+200B, which Unicode once
    /// counted among them.
    package static let whitespaces = ScalarSet { scalar in
        scalar == "\t" || scalar == "\u{200B}" || scalar.properties.generalCategory == .spaceSeparator
    }

    /// U+000A to U+000D, U+0085, U+2028 and U+2029.
    package static let newlines = ScalarSet { scalar in
        (0x0A...0x0D).contains(scalar.value) || [0x85, 0x2028, 0x2029].contains(scalar.value)
    }

    /// ``whitespaces`` and ``newlines``.
    package static let whitespacesAndNewlines = whitespaces.union(newlines)

    /// Control and format characters: Unicode categories Cc and Cf, by the Unicode version of the Swift runtime.
    package static let controlCharacters = ScalarSet { scalar in
        switch scalar.properties.generalCategory {
        case .control, .format: true
        default: false
        }
    }

    /// Letters, marks and numbers: Unicode categories L*, M* and N*, by the Unicode version of the Swift runtime.
    package static let alphanumerics = ScalarSet { scalar in
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .nonspacingMark, .spacingMark, .enclosingMark,
            .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    /// Whether the set holds `scalar`.
    package func contains(_ scalar: Unicode.Scalar) -> Bool {
        test(scalar)
    }

    /// The scalars of this set and of `other`.
    package func union(_ other: ScalarSet) -> ScalarSet {
        ScalarSet { self.test($0) || other.test($0) }
    }
}

extension StringProtocol {
    /// Returns the text without the scalars of `set` at its start and end, as `trimmingCharacters(in:)` does.
    package func trimming(_ set: ScalarSet) -> String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !set.contains($0) }),
            let last = scalars.lastIndex(where: { !set.contains($0) })
        else { return "" }
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: scalars[first...last])
        return String(kept)
    }
}
