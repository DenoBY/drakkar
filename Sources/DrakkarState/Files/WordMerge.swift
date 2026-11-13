import DrakkarModel

/// Joins a conflict whose sides changed different words of the same lines.
///
/// The lines of each version are one text, split into `WordDiff`'s words, and compared like
/// `ThreeWayMerge` compares lines: each side's edit is taken where only it changed the base. Edits
/// that touch with no word or space of the base between them are one place both changed, so they
/// stay a conflict; the same edit on both sides is taken once.
enum WordMerge {
    /// Joins the edits of both sides of a conflict.
    ///
    /// - Parameters:
    ///   - base: The lines both sides grew from.
    ///   - left: The left side's lines.
    ///   - right: The right side's lines.
    /// - Returns: The joined lines, `nil` when both sides changed the same place differently, a version
    ///   has no lines or one is too long to match by words.
    static func merge(base: [String], left: [String], right: [String]) -> [String]? {
        // Joined with line feeds, no lines and one empty line are the same text: a deleted line would be lost.
        let versions = [base, left, right]
        guard !versions.contains(where: \.isEmpty) else { return nil }
        let texts = versions.map { $0.joined(separator: "\n") }
        guard texts.allSatisfy({ $0.utf16.count <= WordDiff.maximumLineLength }) else { return nil }
        let words = texts.map(WordDiff.words)
        let merge = ThreeWayMerge(base: words[0], mine: words[1], theirs: words[2])
        guard !merge.differences.contains(where: { $0.origin == .both }) else { return nil }
        return merge.result(merge.automaticChoices).joined().split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }
}
