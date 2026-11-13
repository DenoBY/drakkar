#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The commits `git cherry <upstream> <head>` lists: those of `head` whose patch `upstream` has, and the rest.
package struct CherryMarks: Sendable, Hashable {
    /// Commits whose patch the upstream has, marked `-`.
    package var applied = 0
    /// Commits the upstream lacks, marked `+`.
    package var missing = 0

    package init(applied: Int = 0, missing: Int = 0) {
        self.applied = applied
        self.missing = missing
    }

    /// True when the upstream has the patch of every commit listed, and there is one.
    package var holdsAll: Bool { applied > 0 && missing == 0 }
}

extension GitParser {
    /// Reads the output of `git cherry`: one `+ <commit>` or `- <commit>` line per commit; other lines are skipped.
    package static func cherry(_ output: String) -> CherryMarks {
        var marks = CherryMarks()
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("- ") {
                marks.applied += 1
            } else if line.hasPrefix("+ ") {
                marks.missing += 1
            }
        }
        return marks
    }
}
