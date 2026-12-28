/// Text the user approves by what it shows.
package enum VisibleText {
    package static func of(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard scalars.contains(where: { sign(of: $0) != nil }) else { return text }
        var shown = String.UnicodeScalarView()
        for (place, scalar) in scalars.enumerated() {
            shown.append(isPartOfEmoji(place, in: scalars) ? scalar : sign(of: scalar) ?? scalar)
        }
        return String(shown)
    }

    private static func sign(of scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar.value {
        case 0x09, 0x0A: nil
        case 0..<0x20: Unicode.Scalar(0x2400 + scalar.value)
        case 0x7F: "\u{2421}"
        case 0x80...0x9F, 0x2028, 0x2029, 0xFFF9...0xFFFB: "\u{FFFD}"
        default: scalar.properties.isDefaultIgnorableCodePoint ? "\u{FFFD}" : nil
        }
    }

    /// `❤️` and `👩‍💻` are drawn with an invisible character of their own.
    private static func isPartOfEmoji(_ place: Int, in scalars: [Unicode.Scalar]) -> Bool {
        guard place > 0 else { return false }
        let before = scalars[place - 1]
        switch scalars[place].value {
        case 0xFE0F:
            return isEmoji(before)
        case 0x200D:
            let isAfterEmoji = isEmoji(before) || (before.value == 0xFE0F && isPartOfEmoji(place - 1, in: scalars))
            return isAfterEmoji && place + 1 < scalars.count && isEmoji(scalars[place + 1])
        default:
            return false
        }
    }

    /// Unicode counts the digits, `#` and `*` as emoji too.
    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        !scalar.isASCII && scalar.properties.isEmoji
    }
}
