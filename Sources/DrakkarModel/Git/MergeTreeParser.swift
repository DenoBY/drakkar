#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitParser {
    /// Parses `git merge-tree --write-tree -z [--name-only] [--no-messages] <ours> <theirs>`.
    ///
    /// Works with and without `--name-only`: stage lines (`<mode> <oid> <stage>\t<path>`)
    /// are reduced to their paths, each path listed once.
    ///
    /// - Parameter output: The text git printed.
    /// - Returns: The merged tree, the conflicted paths and git's informational messages.
    package static func mergeTree(_ output: String) -> MergeTreeResult {
        var tokens = nulFields(output)[...]
        guard let tree = tokens.popFirst(), !tree.isEmpty else {
            return MergeTreeResult(tree: nil, conflictedPaths: [])
        }
        var paths: [String] = []
        var seen: Set<String> = []
        // An empty field separates the conflicted files from the messages.
        while let token = tokens.popFirst(), !token.isEmpty {
            let path = stagePath(token) ?? token
            if seen.insert(path).inserted {
                paths.append(path)
            }
        }
        var messages: [MergeTreeResult.Message] = []
        while let countField = tokens.popFirst() {
            guard let count = Int(countField), count >= 0, tokens.count - 2 >= count else { break }
            let messagePaths = Array(tokens.prefix(count))
            tokens = tokens.dropFirst(count)
            guard let kind = tokens.popFirst(), let text = tokens.popFirst() else { break }
            messages.append(
                MergeTreeResult.Message(
                    paths: messagePaths,
                    kind: kind,
                    text: text.trimming(.newlines)
                )
            )
        }
        return MergeTreeResult(tree: tree, conflictedPaths: paths, messages: messages)
    }

    /// Returns the path of a `<mode> <oid> <stage>\t<path>` line, `nil` for a bare path.
    private static func stagePath(_ token: String) -> String? {
        let parts = token.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let stage = parts[0].split(separator: " ")
        let isStageLine =
            stage.count == 3 && stage[0].allSatisfy(\.isNumber) && stage[1].allSatisfy(\.isHexDigit)
            && ["1", "2", "3"].contains(stage[2])
        return isStageLine ? String(parts[1]) : nil
    }
}
