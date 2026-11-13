#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The local branches whose commits are kept elsewhere: in HEAD, or in the branch's own upstream.
///
/// Looser than `git branch -d`, which asks only the upstream of a branch that has one.
package struct MergedBranches: Codable, Sendable, Hashable {
    /// Local branches HEAD holds, by short name.
    package var intoHead: Set<String>
    /// Local branches their own upstream holds, by short name, with that upstream's full ref name, such as
    /// `refs/remotes/origin/x`; HEAD may hold them too.
    package var intoUpstream: [String: String]

    package init(intoHead: Set<String> = [], intoUpstream: [String: String] = [:]) {
        self.intoHead = intoHead
        self.intoUpstream = intoUpstream
    }

    /// Returns true when the local branch `name` stays merged once the refs `deleted` are gone.
    ///
    /// - Parameters:
    ///   - name: The local branch, a short name.
    ///   - deleted: Full ref names deleted with it: a branch merged only into its upstream is not merged when
    ///     that upstream goes too.
    /// - Returns: Whether its commits are kept elsewhere.
    package func isMerged(_ name: String, deleting deleted: Set<String>) -> Bool {
        if intoHead.contains(name) { return true }
        guard let upstream = intoUpstream[name] else { return false }
        return !deleted.contains(upstream)
    }
}

extension GitParser {
    /// Arguments to pass to git for the local branches HEAD holds, one full ref name per line.
    package static let mergedIntoHeadArguments = ["for-each-ref", "--merged=HEAD", "--format=%(refname)", "refs/heads"]

    /// Arguments to pass to git for `mergedIntoUpstream(_:)`: each local branch with its upstream and how the two
    /// compare.
    ///
    /// `trackshort` rather than `track`: git translates the words of `track` (`[gone]`, `[ahead 1]`).
    package static let upstreamTrackArguments = [
        "for-each-ref", "--format=%(refname)%1f%(upstream)%1f%(upstream:trackshort)", "refs/heads",
    ]

    /// Parses ``mergedIntoHeadArguments`` output into short branch names.
    package static func mergedIntoHead(_ output: String) -> Set<String> {
        let prefix = "refs/heads/"
        return Set(
            fields(output, separator: UInt8(ascii: "\n"))
                .filter { $0.hasPrefix(prefix) && $0.count > prefix.count }
                .map { String($0.dropFirst(prefix.count)) }
        )
    }

    /// Parses ``upstreamTrackArguments`` output for the local branches their upstream holds.
    ///
    /// An upstream holds its branch when the branch is in sync (`=`) or behind (`<`). A gone upstream prints no
    /// comparison, like a branch without one, and holds nothing.
    /// - Parameter output: The text git printed.
    /// - Returns: The short branch names, each with its upstream's full ref name.
    package static func mergedIntoUpstream(_ output: String) -> [String: String] {
        let prefix = "refs/heads/"
        var merged: [String: String] = [:]
        for line in fields(output, separator: UInt8(ascii: "\n")) {
            let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0].hasPrefix(prefix), !parts[1].isEmpty, ["=", "<"].contains(parts[2])
            else { continue }
            merged[String(parts[0].dropFirst(prefix.count))] = parts[1]
        }
        return merged
    }
}
