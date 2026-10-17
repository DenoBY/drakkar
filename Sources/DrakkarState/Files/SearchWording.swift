import Foundation

/// The counter of a search, worded the same in ⌘F of the editor and of a conversation and in ⇧⌘F.
package nonisolated enum SearchCounter {
    /// What every counter says when the query found nothing.
    package static let none = "No matches"

    /// The current match among all, such as `3 of 10`.
    package static func position(_ index: Int, of total: Int) -> String {
        "\(index + 1) of \(total)"
    }

    /// The total of Find in files, such as `10 matches in 4 files · 1 ignored`.
    ///
    /// A search that stopped at its line limit has more than it counts: `2000 matches+`. Files git
    /// ignores are written only when there are some.
    package static func summary(matches: Int, files: Int, isTruncated: Bool, ignoredFiles: Int) -> String {
        let matchWords = matches == 1 ? "1 match" : "\(matches) matches"
        let fileWords = files == 1 ? "1 file" : "\(files) files"
        let ignored = ignoredFiles > 0 ? " · \(ignoredFiles) ignored" : ""
        return "\(matchWords)\(isTruncated ? "+" : "") in \(fileWords)\(ignored)"
    }
}

/// Why a regular expression found nothing, with what to do about it.
package nonisolated enum RegexProblem: Sendable, Hashable {
    /// The expression does not compile.
    case broken
    /// The expression ran past ``TextQuery/timeLimit`` and was stopped.
    case tooSlow

    /// The red word in place of the counter.
    package var label: String {
        switch self {
        case .broken: "Bad regex"
        case .tooSlow: "Regex too slow"
        }
    }

    /// The one-line hint beside the label in the find bar.
    package var hint: String {
        switch self {
        case .broken: "turn off .* to search the text as typed"
        case .tooSlow: "stopped after \(Self.limit) · simplify it or turn off .*"
        }
    }

    /// The full explanation under the title of an empty Find in files.
    package var explanation: String {
        switch self {
        case .broken:
            "Not a valid regular expression: check brackets and escapes, or turn off .* to search the text as typed."
        case .tooSlow:
            "The regex ran past \(Self.limit) on these files and was stopped. "
                + "Simplify it — nested repeats like (a+)+ are the usual cause — or turn off .*."
        }
    }

    /// The time limit in words: `1 s`.
    private static var limit: String {
        "\(TextQuery.timeLimit.components.seconds) s"
    }
}

extension TextQuery.Outcome {
    /// Why the search found nothing; `nil` when it ran.
    package nonisolated var problem: RegexProblem? {
        switch self {
        case .found: nil
        case .broken: .broken
        case .tooSlow: .tooSlow
        }
    }
}
