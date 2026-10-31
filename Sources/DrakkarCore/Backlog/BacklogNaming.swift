import Foundation

/// The name and branch type of the workspace Start agent makes for a backlog task.
package enum BacklogNaming {
    /// The longest name, `-2` and the like included.
    package static let maxNameLength = 30
    /// The most words of the title a name keeps.
    package static let maxWords = 3
    /// Words that say little about a task, left out of its name.
    package static let serviceWords: Set<String> = [
        "the", "a", "an", "in", "on", "of", "to", "for", "after", "before", "and", "or", "with", "from", "at",
        "by", "is", "it", "its", "into", "over", "per", "via", "as",
    ]

    /// Returns the name for a task with `title`: up to ``maxWords`` significant words, kebab-case, at most
    /// ``maxNameLength`` characters, cut at a word.
    ///
    /// Numbers before the first word, such as the task's own `#31`, are left out: the task's number lives in
    /// Drakkar, not in the branch.
    package static func name(fromTitle title: String) -> String {
        var words = BranchName.slug(from: title, maxLength: Int.max)
            .split(separator: "-")
            .map(String.init)
            .filter { !serviceWords.contains($0) }
        while let first = words.first, first.allSatisfy(\.isNumber) { words.removeFirst() }
        let name = fitted(Array(words.prefix(maxWords)), within: maxNameLength)
        return name.isEmpty ? ChildWorkspaceNaming.fallbackName : name
    }

    /// Returns `name` for the first attempt and `name-2`, `name-3` for the next, shortened at a word so the
    /// whole stays within ``maxNameLength``.
    ///
    /// - Parameters:
    ///   - name: The name from ``name(fromTitle:)``.
    ///   - attempt: 1 for the name as it is; 2 and on when the ones before are taken.
    /// - Returns: The name to try.
    package static func name(_ name: String, attempt: Int) -> String {
        guard attempt > 1 else { return name }
        let suffix = "-\(attempt)"
        let base = fitted(name.split(separator: "-").map(String.init), within: maxNameLength - suffix.count)
        return base + suffix
    }

    /// Returns the branch type for a task's label among the types Settings offer, the first offered (the
    /// default) when the task has no label or its type is not offered.
    ///
    /// - Parameters:
    ///   - label: The task's label.
    ///   - offered: The types in Settings, in their order.
    /// - Returns: The offered spelling of the type; `nil` when Settings offer none.
    package static func branchType(for label: BacklogLabel?, offered: [String]) -> String? {
        ChildWorkspaceNaming.branchType(label?.branchType, offered: offered)
    }

    /// Joins `words` with `-`, dropping words from the end until the name fits; a single word too long is cut.
    private static func fitted(_ words: [String], within limit: Int) -> String {
        var words = words
        var name = words.joined(separator: "-")
        while name.count > limit, words.count > 1 {
            words.removeLast()
            name = words.joined(separator: "-")
        }
        guard name.count > limit else { return name }
        var cut = String(name.prefix(limit))
        while cut.hasSuffix("-") { cut.removeLast() }
        return cut
    }
}
