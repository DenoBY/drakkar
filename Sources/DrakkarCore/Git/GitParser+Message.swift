extension GitParser {
    /// The message without its subject, the first paragraph: the rest from the first blank line on, with the
    /// lines of each paragraph joined into one, so they wrap to the column.
    ///
    /// List items (`-`, `*`, `•`, `1.`, `1)`), trailers such as `Co-authored-by: …` and blank lines stay as in
    /// the commit.
    package static func commitBody(of message: String) -> String {
        // `\r\n` is one character, a newline too.
        let lines = message.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let isBlank: (Substring) -> Bool = { $0.allSatisfy(\.isWhitespace) }
        guard let gap = lines.firstIndex(where: isBlank) else { return "" }
        var joined: [String] = []
        for line in lines[gap...].drop(while: isBlank) {
            if let last = joined.last, !isBlank(line), !isBlank(Substring(last)), !startsOwnLine(line) {
                joined[joined.count - 1] = last + " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                joined.append(String(line))
            }
        }
        while let last = joined.last, isBlank(Substring(last)) { joined.removeLast() }
        return joined.joined(separator: "\n")
    }

    /// True for a list item or a trailer, which keep their own line.
    private static func startsOwnLine(_ line: Substring) -> Bool {
        let text = line.drop(while: \.isWhitespace)
        if ["- ", "* ", "• "].contains(where: { text.hasPrefix($0) }) { return true }
        let digits = text.prefix(while: \.isNumber)
        if !digits.isEmpty, [". ", ") "].contains(where: { text.dropFirst(digits.count).hasPrefix($0) }) {
            return true
        }
        guard let colon = line.firstRange(of: ": ") else { return false }
        let key = line[..<colon.lowerBound]
        return !key.isEmpty && key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}
