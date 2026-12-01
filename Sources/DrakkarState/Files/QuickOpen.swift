import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// A file Open file can open: a path in one copy of the project.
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
        var exactness = Exactness.inexact
    }

    /// Whether a candidate's path is the query's, which puts it above every other match.
    private enum Exactness: Int, Comparable {
        /// The path, in the copy the query named, or in any copy when it named none.
        case here
        /// The path, in another copy.
        case elsewhere
        case inexact

        static func < (lhs: Exactness, rhs: Exactness) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// Candidates checked between two looks at cancellation.
    private static let cancellationStride = 512

    /// Candidates of the active copy, its ignored files, then the files that differ in the other copies.
    ///
    /// An unchanged file is the same in every copy, so it is listed once, in the active copy;
    /// a file changed in another copy is listed again with that copy's name. Files in excluded folders, git's
    /// or ignored, are left out unless ``QuickOpenCandidate/Copy/includesExcluded``.
    package static func candidates(
        active: QuickOpenCandidate.Copy,
        others: [QuickOpenCandidate.Copy]
    ) -> [QuickOpenCandidate] {
        // A deleted file git still lists has nothing to open.
        var result = active.files.filter { active.shows($0) && active.marks[$0] != .deleted }.map {
            QuickOpenCandidate(copy: active.root, copyName: active.name, path: $0, mark: active.marks[$0])
        }
        result += active.ignoredFiles.filter(active.shows).map {
            QuickOpenCandidate(copy: active.root, copyName: active.name, path: $0, mark: .ignored)
        }
        for other in others {
            for (path, mark) in other.marks where mark.isChange && mark != .deleted && other.shows(path) {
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
    /// The query is read as ``QuickOpenQuery``: its line is left out, and a file whose path is the
    /// query's comes first. An absolute path inside a copy is matched without the copy's root; one
    /// outside every copy lists the files it ends with, the longest first.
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
        let path = QuickOpenQuery(query).path
        guard !path.isEmpty else { return unranked(candidates, limit: limit) }
        guard path.hasPrefix("/") else { return rank(path, in: candidates, copy: nil, limit: limit) }
        let roots = Set(candidates.map(\.copy)).map { root in
            let text = root.path(percentEncoded: false)
            return (url: root, path: text.hasSuffix("/") ? String(text.dropLast()) : text)
        }
        let inside = roots.filter { path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
        guard let inside else { return ending(path, in: candidates, limit: limit) }
        return rank(String(path.dropFirst(inside.path.count + 1)), in: candidates, copy: inside.url, limit: limit)
    }

    /// Changed files first, then the rest, ignored ones last.
    private static func unranked(_ candidates: [QuickOpenCandidate], limit: Int) -> [QuickOpenMatch] {
        let group = { (candidate: QuickOpenCandidate) in
            candidate.mark == .ignored ? 2 : (candidate.mark?.isChange == true ? 0 : 1)
        }
        let changedFirst = candidates.sorted { (group($0), $0.path) < (group($1), $1.path) }
        return changedFirst.prefix(limit).map { QuickOpenMatch(candidate: $0, nameMatches: []) }
    }

    /// Ranks for a name or a path relative to a copy; the file at that path comes first, in `copy` before the others.
    private static func rank(_ needle: String, in candidates: [QuickOpenCandidate], copy: URL?, limit: Int)
        -> [QuickOpenMatch]
    {
        let byPath = needle.contains("/")
        var scored: [Scored] = []
        for (index, candidate) in candidates.enumerated() {
            if index % cancellationStride == 0, Task.isCancelled { return [] }
            guard var found = score(needle, candidate, byPath: byPath) else { continue }
            if candidate.path == needle { found.exactness = copy == nil || candidate.copy == copy ? .here : .elsewhere }
            scored.append(found)
        }
        scored.sort { lhs, rhs in
            if lhs.exactness != rhs.exactness { return lhs.exactness < rhs.exactness }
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

    /// The files an absolute path outside every copy ends with, the longest path first.
    private static func ending(_ path: String, in candidates: [QuickOpenCandidate], limit: Int) -> [QuickOpenMatch] {
        var found: [QuickOpenCandidate] = []
        for (index, candidate) in candidates.enumerated() {
            if index % cancellationStride == 0, Task.isCancelled { return [] }
            if path.hasSuffix("/" + candidate.path) { found.append(candidate) }
        }
        found.sort { lhs, rhs in
            if lhs.path.count != rhs.path.count { return lhs.path.count > rhs.path.count }
            if (lhs.mark == .ignored) != (rhs.mark == .ignored) { return rhs.mark == .ignored }
            return lhs.copyName < rhs.copyName
        }
        return found.prefix(limit).map { QuickOpenMatch(candidate: $0, nameMatches: Array(0..<$0.name.utf16.count)) }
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
        /// Files inside ignored entries, listed after the copy's own.
        package var ignoredFiles: [String]
        /// Include excluded: files in excluded folders are listed too.
        package var includesExcluded: Bool
        /// Where the repositories nested in the copy start (`web/`): excluded folders count from each of them too.
        package var roots: [String]
        /// The folders the project leaves out.
        package var excluded: ExcludedFolders

        package init(
            root: URL,
            name: String,
            files: [String],
            marks: [String: GitMark],
            ignoredFiles: [String] = [],
            includesExcluded: Bool = false,
            roots: [String] = [],
            excluded: ExcludedFolders = .standard
        ) {
            self.root = root
            self.name = name
            self.files = files
            self.marks = marks
            self.ignoredFiles = ignoredFiles
            self.includesExcluded = includesExcluded
            self.roots = roots
            self.excluded = excluded
        }

        /// Whether Open file lists a file of the copy: any with Include excluded, else none in an excluded folder.
        func shows(_ path: String) -> Bool {
            includesExcluded || !excluded.isExcluded(path, roots: roots)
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
