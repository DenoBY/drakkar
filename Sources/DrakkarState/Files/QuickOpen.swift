import DrakkarCore
import Foundation
import Observation

/// A file Open file (⌘P) can open: a path in one copy of the project.
package nonisolated struct QuickOpenCandidate: Sendable, Hashable {
    /// Root of the copy.
    package var copy: URL
    /// Name of the copy: `main`, `fix-reattach`.
    package var copyName: String
    /// Path relative to the copy's root.
    package var path: String
    package var mark: GitMark?
    /// The file name, after the last `/`.
    package let name: String

    package init(copy: URL, copyName: String, path: String, mark: GitMark? = nil) {
        self.copy = copy
        self.copyName = copyName
        self.path = path
        self.mark = mark
        // Split once here: ranking reads the name of every file on every keystroke.
        name = path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The folder part with its trailing `/`, empty at the root.
    package var folder: String {
        String(path.dropLast(name.count))
    }
}

/// A ranked row of Open file.
package nonisolated struct QuickOpenMatch: Sendable, Hashable {
    package var candidate: QuickOpenCandidate
    /// UTF-16 offsets of the matched letters in the file name.
    package var nameMatches: [Int]
}

/// Ranks files for Open file: fuzzy on the file name.
package nonisolated enum QuickOpen {
    /// A match with the quality it is ordered by.
    private struct Scored {
        var match: QuickOpenMatch
        var tier: FuzzyMatch.Tier
        var score: Int
        /// Length of the path, the first tie-break.
        var length: Int
    }

    /// Candidates checked between two looks at cancellation.
    private static let cancellationStride = 512

    /// Candidates of the active copy, its ignored files, then the files that differ in the other copies.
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
        result += active.ignoredFiles.map {
            QuickOpenCandidate(copy: active.root, copyName: active.name, path: $0, mark: .ignored)
        }
        for other in others {
            for (path, mark) in other.marks where mark.isChange {
                result.append(QuickOpenCandidate(copy: other.root, copyName: other.name, path: path, mark: mark))
            }
        }
        return result
    }

    /// Builds the candidates off the main actor: a project can hold tens of thousands of files.
    @concurrent
    package static func makeCandidates(
        active: QuickOpenCandidate.Copy,
        others: [QuickOpenCandidate.Copy]
    ) async -> [QuickOpenCandidate] {
        candidates(active: active, others: others)
    }

    /// Ranks off the main actor; see ``rank(_:in:limit:)``.
    @concurrent
    package static func ranked(_ query: String, in candidates: [QuickOpenCandidate], limit: Int) async
        -> [QuickOpenMatch]
    {
        rank(query, in: candidates, limit: limit)
    }

    /// Orders candidates for a query; an empty query keeps changed files first.
    ///
    /// Ignored files come after the project's, whatever their match.
    ///
    /// Stops early and returns nothing when the current task is cancelled, as it is when a
    /// newer query replaced this one.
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
            let group = { (candidate: QuickOpenCandidate) in
                candidate.mark == .ignored ? 2 : (candidate.mark?.isChange == true ? 0 : 1)
            }
            let changedFirst = candidates.sorted { (group($0), $0.path) < (group($1), $1.path) }
            return changedFirst.prefix(limit).map { QuickOpenMatch(candidate: $0, nameMatches: []) }
        }
        let byPath = trimmed.contains("/")
        var scored: [Scored] = []
        for (index, candidate) in candidates.enumerated() {
            if index % cancellationStride == 0, Task.isCancelled { return [] }
            if let found = score(trimmed, candidate, byPath: byPath) { scored.append(found) }
        }
        scored.sort { lhs, rhs in
            let lhsIgnored = lhs.match.candidate.mark == .ignored
            if lhsIgnored != (rhs.match.candidate.mark == .ignored) { return !lhsIgnored }
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            let left = lhs.match.candidate
            let right = rhs.match.candidate
            return (left.path, left.copyName) < (right.path, right.copyName)
        }
        return scored.prefix(limit).map(\.match)
    }

    private static func score(_ query: String, _ candidate: QuickOpenCandidate, byPath: Bool) -> Scored? {
        let length = candidate.path.utf8.count
        if byPath {
            guard let fuzzy = FuzzyMatcher.match(query, candidate.path) else { return nil }
            let nameStart = candidate.path.utf16.count - candidate.name.utf16.count
            let inName = fuzzy.positions.filter { $0 >= nameStart }.map { $0 - nameStart }
            return Scored(
                match: QuickOpenMatch(candidate: candidate, nameMatches: inName),
                tier: fuzzy.tier,
                score: fuzzy.score,
                length: length
            )
        }
        let name = candidate.name
        // Neither a fuzzy match nor a match inside a word without the letters in order.
        guard FuzzyMatcher.containsSubsequence(query, in: name) else { return nil }
        if let fuzzy = FuzzyMatcher.match(query, name) {
            return Scored(
                match: QuickOpenMatch(candidate: candidate, nameMatches: fuzzy.positions),
                tier: fuzzy.tier,
                score: fuzzy.score,
                length: length
            )
        }
        guard let found = name.range(of: query, options: .caseInsensitive) else { return nil }
        // Inside a word (`conn` in `test_reconnect.py`): below every word-start match.
        let start = name.utf16.distance(from: name.startIndex, to: found.lowerBound)
        return Scored(
            match: QuickOpenMatch(candidate: candidate, nameMatches: Array(start..<(start + query.utf16.count))),
            tier: .fuzzy,
            score: Int.min / 2,
            length: length
        )
    }
}

extension QuickOpenCandidate {
    /// A copy's files and marks, as Open file searches them.
    package nonisolated struct Copy: Sendable, Hashable {
        package var root: URL
        package var name: String
        package var files: [String]
        package var marks: [String: GitMark]
        /// Files inside ignored folders, listed with Include ignored.
        package var ignoredFiles: [String]

        package init(root: URL, name: String, files: [String], marks: [String: GitMark], ignoredFiles: [String] = []) {
            self.root = root
            self.name = name
            self.files = files
            self.marks = marks
            self.ignoredFiles = ignoredFiles
        }
    }
}

/// Open file's results for what is typed, ranked off the main actor.
///
/// Each keystroke cancels the ranking of the one before; only the newest query's results are
/// shown, so a slow earlier ranking never replaces a later one.
@MainActor
@Observable
package final class QuickOpenSearch {
    /// Best matches of the newest query ranked, best first.
    package private(set) var matches: [QuickOpenMatch] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var shownGeneration = 0
    @ObservationIgnored private var source: Source?
    @ObservationIgnored private var candidates: Task<[QuickOpenCandidate], Never>?

    /// The copies candidates were built from; new listings build them again.
    private struct Source: Equatable {
        var active: QuickOpenCandidate.Copy
        var others: [QuickOpenCandidate.Copy]
    }

    /// Creates an empty search.
    package init() {}

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        task?.cancel()
        candidates?.cancel()
    }

    /// Ranks the files of `active` and the changed files of `others` for `query`.
    ///
    /// - Parameters:
    ///   - query: What was typed.
    ///   - active: The copy the files come from.
    ///   - others: Copies whose changed files are listed too.
    ///   - limit: Rows to keep at most.
    package func search(
        _ query: String,
        active: QuickOpenCandidate.Copy,
        others: [QuickOpenCandidate.Copy],
        limit: Int
    ) {
        let wanted = Source(active: active, others: others)
        if wanted != source || candidates == nil {
            source = wanted
            candidates?.cancel()
            candidates = Task { await QuickOpen.makeCandidates(active: active, others: others) }
        }
        generation += 1
        let current = generation
        let pending = candidates
        task?.cancel()
        task = Task { [weak self] in
            guard let all = await pending?.value else { return }
            let found = await QuickOpen.ranked(query, in: all, limit: limit)
            // Re-check after await: a newer query may have started meanwhile.
            guard let self, !Task.isCancelled, current == self.generation else { return }
            self.matches = found
            self.shownGeneration = current
        }
    }

    /// True when ``matches`` belong to the newest call of ``search(_:active:others:limit:)``.
    package var isSettled: Bool {
        shownGeneration == generation
    }

    /// Waits until the newest query is ranked, or its ranking is cancelled.
    package func settle() async {
        while !isSettled, let task, !task.isCancelled {
            await task.value
        }
    }

    /// Stops ranking.
    package func cancel() {
        task?.cancel()
        candidates?.cancel()
    }
}
