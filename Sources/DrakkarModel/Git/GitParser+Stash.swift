#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An entry of the stash that a merge into the main checkout made and did not put back.
package struct MergeStash: Codable, Sendable, Hashable {
    /// The message a merge gives the entry, followed by what it merged.
    package static let message = "Drakkar: before merging "

    /// Its place in the stash, the `n` of `stash@{n}`.
    package var index: Int
    /// The stash commit.
    package var commit: String
    /// What the merge merged, such as `feature/form`.
    package var merged: String

    package init(index: Int, commit: String, merged: String) {
        self.index = index
        self.commit = commit
        self.merged = merged
    }
}

extension GitParser {
    /// Arguments to pass to git for `mergeStashes(_:)`: the stash's entries, newest first.
    package static let stashArguments = ["log", "-z", "--walk-reflogs", "--format=%H %gs", "refs/stash", "--"]

    /// Parses `git log -z --walk-reflogs --format='%H %gs' refs/stash`: the entries whose subject,
    /// `On main: Drakkar: before merging feature/form`, a merge gave them; a record of another shape is
    /// skipped but keeps its place.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: The merges' entries, newest first, each with its `stash@{n}` place.
    package static func mergeStashes(_ output: String) -> [MergeStash] {
        nulFields(output).enumerated().compactMap { index, record in
            let parts = record.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let range = parts[1].firstRange(of: ": " + MergeStash.message) else { return nil }
            return MergeStash(index: index, commit: parts[0], merged: String(parts[1][range.upperBound...]))
        }
    }
}
