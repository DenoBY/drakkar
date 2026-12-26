extension [String] {
    /// The words as a sentence joins them: `a`, `a and b`, `a, b and c`.
    package var sentenceList: String {
        guard let last, count > 1 else { return first ?? "" }
        return dropLast().joined(separator: ", ") + " and " + last
    }
}
