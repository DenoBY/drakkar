import DrakkarCore
import Foundation

/// A file Open file (⌘P) can open: a path in one copy of the project.
package struct QuickOpenCandidate: Sendable, Hashable {
    /// Root of the copy.
    package var copy: URL
    /// Name of the copy: `main`, `fix-reattach`.
    package var copyName: String
    /// Path relative to the copy's root.
    package var path: String
    package var mark: GitMark?

    package init(copy: URL, copyName: String, path: String, mark: GitMark? = nil) {
        self.copy = copy
        self.copyName = copyName
        self.path = path
        self.mark = mark
    }

    /// The file name, after the last `/`.
    package var name: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder part with its trailing `/`, empty at the root.
    package var folder: String {
        String(path.dropLast(name.count))
    }
}

/// A ranked row of Open file.
package struct QuickOpenMatch: Sendable, Hashable {
    package var candidate: QuickOpenCandidate
    /// UTF-16 offsets of the matched letters in the file name.
    package var nameMatches: [Int]
}

/// Ranks files for Open file: fuzzy on the file name.
package enum QuickOpen {
    /// A match with the quality it is ordered by.
    private struct Scored {
        var match: QuickOpenMatch
        var tier: FuzzyMatch.Tier
        var score: Int
    }

    /// Candidates of the active copy, then the files that differ in the other copies.
    ///
    /// An unchanged file is the same in every copy, so it is listed once, in the active copy;
    /// a file changed in another copy is listed again with that copy's name.
    package static func candidates(
        active: QuickOpenCandidate.Copy,
        others: [QuickOpenCandidate.Copy]
    ) -> [QuickOpenCandidate] {
        var result = active.files.map {
            QuickOpenCandidate(copy: active.root, copyName: active.name, path: $0, mark: active.marks[$0])
        }
        for other in others {
            for (path, mark) in other.marks where mark.isChange {
                result.append(QuickOpenCandidate(copy: other.root, copyName: other.name, path: path, mark: mark))
            }
        }
        return result
    }

    /// Orders candidates for a query; an empty query keeps changed files first.
    ///
    /// - Parameters:
    ///   - query: What was typed; with a `/` it matches the whole path.
    ///   - candidates: Files to rank.
    ///   - limit: Rows to return at most.
    /// - Returns: Best first.
    package static func rank(_ query: String, in candidates: [QuickOpenCandidate], limit: Int = 50)
        -> [QuickOpenMatch]
    {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            let changedFirst = candidates.sorted {
                ($0.mark?.isChange == true ? 0 : 1, $0.path) < ($1.mark?.isChange == true ? 0 : 1, $1.path)
            }
            return changedFirst.prefix(limit).map { QuickOpenMatch(candidate: $0, nameMatches: []) }
        }
        let byPath = trimmed.contains("/")
        var scored: [Scored] = []
        for candidate in candidates {
            if byPath {
                guard let fuzzy = FuzzyMatcher.match(trimmed, candidate.path) else { continue }
                let nameStart = candidate.folder.utf16.count
                let inName = fuzzy.positions.filter { $0 >= nameStart }.map { $0 - nameStart }
                scored.append(
                    Scored(
                        match: QuickOpenMatch(candidate: candidate, nameMatches: inName),
                        tier: fuzzy.tier,
                        score: fuzzy.score
                    )
                )
            } else if let fuzzy = FuzzyMatcher.match(trimmed, candidate.name) {
                scored.append(
                    Scored(
                        match: QuickOpenMatch(candidate: candidate, nameMatches: fuzzy.positions),
                        tier: fuzzy.tier,
                        score: fuzzy.score
                    )
                )
            } else if let found = candidate.name.range(of: trimmed, options: .caseInsensitive) {
                // Inside a word (`conn` in `test_reconnect.py`): below every word-start match.
                let start = candidate.name.utf16.distance(from: candidate.name.startIndex, to: found.lowerBound)
                let positions = Array(start..<(start + trimmed.utf16.count))
                scored.append(
                    Scored(
                        match: QuickOpenMatch(candidate: candidate, nameMatches: positions),
                        tier: .fuzzy,
                        score: Int.min / 2
                    )
                )
            }
        }
        scored.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let left = lhs.match.candidate
            let right = rhs.match.candidate
            if left.path.count != right.path.count { return left.path.count < right.path.count }
            return (left.path, left.copyName) < (right.path, right.copyName)
        }
        return scored.prefix(limit).map(\.match)
    }
}

extension QuickOpenCandidate {
    /// A copy's files and marks, as Open file searches them.
    package struct Copy: Sendable, Hashable {
        package var root: URL
        package var name: String
        package var files: [String]
        package var marks: [String: GitMark]

        package init(root: URL, name: String, files: [String], marks: [String: GitMark]) {
            self.root = root
            self.name = name
            self.files = files
            self.marks = marks
        }
    }
}
