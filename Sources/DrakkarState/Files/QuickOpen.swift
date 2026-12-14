import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// A file Open file can open, or a folder it can show in the Files tree: a path in one copy of the project.
package nonisolated struct QuickOpenCandidate: Sendable, Hashable {
    /// Root of the copy.
    package var copy: URL
    /// Name of the copy: `main`, `fix-reattach`.
    package var copyName: String
    /// Path relative to the copy's root; a folder's without the trailing `/`.
    package var path: String
    package var mark: GitMark?
    package var isFolder: Bool
    /// The file or folder name, after the last `/`.
    package let name: String

    package init(copy: URL, copyName: String, path: String, mark: GitMark? = nil, isFolder: Bool = false) {
        self.copy = copy
        self.copyName = copyName
        self.path = path
        self.mark = mark
        self.isFolder = isFolder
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

/// Ranks files and folders for Open file: fuzzy on the name.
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

    /// Candidates of the active copy, its ignored files and its folders, then the files that differ in the other copies.
    ///
    /// An unchanged file is the same in every copy, so it is listed once, in the active copy;
    /// a file changed in another copy is listed again with that copy's name. Folders come from the active copy
    /// only: the Files tree shows the copy of the tab in front. Files and folders in excluded folders, git's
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
        result += folders(of: active)
        for other in others {
            for (path, mark) in other.marks where mark.isChange && mark != .deleted && other.shows(path) {
                result.append(QuickOpenCandidate(copy: other.root, copyName: other.name, path: path, mark: mark))
            }
        }
        return result
    }

    /// The folders of a copy: those above its files and ignored files, and its ignored folders; a folder git
    /// ignores, or one inside such a folder, is marked ignored.
    private static func folders(of copy: QuickOpenCandidate.Copy) -> [QuickOpenCandidate] {
        var folders = Set<String>()
        // A folder whose files are all gone from disk is gone too.
        for file in copy.files where copy.marks[file] != .deleted && copy.shows(file) {
            insertFolders(above: file, into: &folders)
        }
        for file in copy.ignoredFiles where copy.shows(file) { insertFolders(above: file, into: &folders) }
        for entry in copy.ignored where entry.hasSuffix("/") && copy.shows(entry) {
            let path = String(entry.dropLast())
            folders.insert(path)
            insertFolders(above: path, into: &folders)
        }
        let ignored = IgnoredPaths(copy.ignored)
        return folders.filter { copy.shows($0 + "/") }.map {
            QuickOpenCandidate(
                copy: copy.root,
                copyName: copy.name,
                path: $0,
                mark: ignored.contains($0) ? .ignored : nil,
                isFolder: true
            )
        }
    }

    /// Adds the folders above `path` to `folders`, unless the tree never shows its name (`.DS_Store`).
    private static func insertFolders(above path: String, into folders: inout Set<String>) {
        guard let name = path.split(separator: "/").last, !NoisePaths.alwaysHidden.contains(String(name)) else {
            return
        }
        var end = path.endIndex
        // From the entry's own folder up; a folder met before had its parents added then.
        while let slash = path[..<end].lastIndex(of: "/") {
            guard folders.insert(String(path[..<slash])).inserted else { break }
            end = slash
        }
    }

    /// The count on the right of Open file's footer: `2 files in 1 copy`, `4 folders in main`, `7 matches · 1 ignored`.
    ///
    /// Files and folders together are matches. Ignored ones, when there are some, are counted in place of `place`.
    ///
    /// - Parameters:
    ///   - matches: The rows listed.
    ///   - place: Where they come from: `in main`, `in 2 copies`.
    /// - Returns: The count.
    package static func count(of matches: [QuickOpenMatch], place: String) -> String {
        let folders = matches.count { $0.candidate.isFolder }
        let files = matches.count - folders
        let listed =
            if folders > 0, files > 0 {
                "\(matches.count) matches"
            } else if folders > 0 {
                folders == 1 ? "1 folder" : "\(folders) folders"
            } else {
                files == 1 ? "1 file" : "\(files) files"
            }
        let ignored = matches.count { $0.candidate.mark == .ignored }
        return ignored > 0 ? "\(listed) · \(ignored) ignored" : "\(listed) \(place)"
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

    /// Orders candidates for a query; an empty query lists files only, changed ones first.
    ///
    /// The query is read as ``QuickOpenQuery``: its line is left out, a `/` at its end lists folders only, and a
    /// file or folder whose path is the query's comes first. An absolute path inside a copy is matched without the copy's root; one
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
        let typed = QuickOpenQuery(query)
        var path = typed.path
        var candidates = candidates
        if typed.listsFoldersOnly {
            path.removeLast()
            candidates = candidates.filter(\.isFolder)
        }
        guard !path.isEmpty else {
            return unranked(typed.listsFoldersOnly ? candidates : candidates.filter { !$0.isFolder }, limit: limit)
        }
        guard path.hasPrefix("/") else { return rank(path, in: candidates, copy: nil, limit: limit) }
        let roots = Set(candidates.map(\.copy)).map { root in
            let text = root.path(percentEncoded: false)
            return (url: root, path: text.hasSuffix("/") ? String(text.dropLast()) : text)
        }
        let inside = roots.filter { PathKey.isStrictlyInside(path, $0.path) }.max { $0.path.count < $1.path.count }
        guard let inside, let relative = PathKey.relative(path, to: inside.path) else {
            return ending(path, in: candidates, limit: limit)
        }
        return rank(relative, in: candidates, copy: inside.url, limit: limit)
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
        /// Git's ignored entries, a folder's ending with `/`: the folders among them are listed, after the copy's own.
        package var ignored: [String]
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
            ignored: [String] = [],
            includesExcluded: Bool = false,
            roots: [String] = [],
            excluded: ExcludedFolders = .standard
        ) {
            self.root = root
            self.name = name
            self.files = files
            self.marks = marks
            self.ignoredFiles = ignoredFiles
            self.ignored = ignored
            self.includesExcluded = includesExcluded
            self.roots = roots
            self.excluded = excluded
        }

        /// Whether Open file lists a file of the copy, or a folder by its path ending with `/`: any with Include
        /// excluded, else none in an excluded folder.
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
