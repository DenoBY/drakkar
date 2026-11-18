import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The file of a match that Find in files previews.
package nonisolated struct SearchPreview: Sendable, Equatable {
    /// One-based number of the first line: 1 for the whole file, the match's line when only that line is known.
    package var first: Int
    package var lines: [String]

    package init(first: Int, lines: [String]) {
        self.first = first
        self.lines = lines
    }
}

/// One match of Find in files.
package nonisolated struct SearchHit: Sendable, Hashable, Identifiable {
    package var id: String { "\(path):\(line):\(range.location)" }
    /// Path relative to the searched copy.
    package var path: String
    /// One-based line.
    package var line: Int
    /// The whole line.
    package var text: String
    /// UTF-16 range of the match in `text`.
    package var range: NSRange
    /// The file is one git ignores.
    package var isIgnored = false
}

/// Where Find in files looks.
package enum SearchScope: Sendable, Hashable {
    /// Every file of the copy.
    case project
    /// One folder of the copy, relative to its root, without the trailing `/`.
    case folder(String)
}

/// Find in files (⇧⌘F): the query, where it looks and what it found, in the active copy.
@Observable
package final class FileSearch {
    package var query = TextQuery()
    package var scope: SearchScope = .project
    /// File name pattern such as `*.py`, `nil` for all files.
    package var mask: String?
    /// The Include excluded box, kept while Drakkar runs.
    package var includesExcluded = false
    package internal(set) var hits: [SearchHit] = []
    /// Number of files the hits are in.
    package internal(set) var fileCount = 0
    /// Number of those files git ignores.
    package internal(set) var ignoredFileCount = 0
    package internal(set) var isSearching = false
    /// Git's error, such as a folder it cannot read.
    package internal(set) var error: String?
    /// Why the regular expression found nothing; `nil` when it ran.
    package internal(set) var problem: RegexProblem?
    /// The copy the last search ran in.
    package internal(set) var copy: URL?
    /// The query the hits, ``problem`` and ``error`` are for; it trails ``query`` until a search of it ends.
    package internal(set) var searchedQuery: TextQuery?
    /// True when the results stopped at the limit.
    package internal(set) var isTruncated = false
    /// Time the query may take over the found lines; tests give it longer, as a busy machine must not
    /// decide what they find.
    @ObservationIgnored package var timeLimit = TextQuery.timeLimit

    @ObservationIgnored weak var store: FilesStore?
    @ObservationIgnored private let files: any ProjectFiles
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Counts searches started, so a slower earlier one never shows its hits over a later one.
    @ObservationIgnored private var runs = 0

    /// Lines git returns at most; a search past it is too broad to read anyway.
    static let lineLimit = 2000

    init(files: any ProjectFiles) {
        self.files = files
    }

    /// The copy the search runs in: the active tab's, else the tree's.
    package var searchedCopy: URL? {
        store.map { $0.active?.copy ?? $0.copyPath }
    }

    /// The pause after a keystroke before the search runs: a search of an ordinary project takes about as long, and
    /// each keystroke cancels the one before, its git with it.
    static let typingPause = Duration.milliseconds(80)

    /// Runs the search again after a short pause, as the query is typed; a search still running stops.
    package func schedule() {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: Self.typingPause)
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    /// Stops the search scheduled or running, as the panel closes: its hits stay for the next time it opens.
    package func cancel() {
        task?.cancel()
        task = nil
    }

    /// Searches now.
    package func run() async {
        runs += 1
        let current = runs
        guard let store, let copy = searchedCopy else { return }
        let query = query
        guard !query.text.isEmpty else {
            clear(copy, for: query)
            return
        }
        if query.isBroken {
            clear(copy, for: query)
            problem = .broken
            return
        }
        let folder: String? = if case .folder(let folder) = scope { folder } else { nil }
        let request = TextSearchRequest(
            pattern: query.text,
            matchCase: query.matchCase,
            wholeWords: query.wholeWords,
            isRegex: query.isRegex,
            folder: folder,
            mask: mask,
            includesExcluded: searchesExcluded
        )
        isSearching = true
        // Only the newest search says when searching is over.
        defer { if current == runs { isSearching = false } }
        let lines: [GrepLine]
        do {
            lines = try await store.searchProjects(request, in: copy, limit: Self.lineLimit)
        } catch is CancellationError {
            return
        } catch {
            guard current == runs else { return }
            clear(copy, for: query)
            self.error = FilesStore.describe(error)
            return
        }
        let ignored = store.tree(of: copy)?.ignored ?? IgnoredPaths([])
        let found = await Self.hits(in: lines, query: query, ignored: ignored, within: timeLimit)
        // Re-check after await: a newer search may have started, for other text, scope, mask or copy.
        guard !Task.isCancelled, current == runs else { return }
        guard let found else {
            clear(copy, for: query)
            problem = .tooSlow
            return
        }
        self.copy = copy
        searchedQuery = query
        error = nil
        problem = nil
        hits = found.hits
        isTruncated = lines.count >= Self.lineLimit || !found.isComplete
        fileCount = Set(found.hits.map(\.path)).count
        ignoredFileCount = Set(found.hits.filter(\.isIgnored).map(\.path)).count
    }

    /// True when the search also reads the excluded folders: the box is ticked, or the scope is an excluded
    /// folder, which holds nothing else, counted from the copy's root or from the project that holds it.
    package var searchesExcluded: Bool {
        guard !includesExcluded else { return true }
        guard case .folder(let folder) = scope else { return false }
        // Each project of a folder of several is searched with exclusions from its own root: `web/build`.
        let roots = searchedCopy.flatMap { copy in store?.nestedRoots(of: copy) } ?? []
        return NoisePaths.isExcluded(folder + "/", roots: roots)
    }

    /// One hit per match: git finds the lines, the query finds the matches in each; hits in ignored files
    /// come after the others.
    ///
    /// Runs off the main actor; the query gives up at `deadline`, by default `limit` after the work starts.
    ///
    /// - Returns: The hits, incomplete when plain text ran past `deadline` on very long lines; `nil` when a
    ///   regular expression did, as the expression is to blame.
    @concurrent
    static func hits(
        in lines: [GrepLine],
        query: TextQuery,
        ignored: IgnoredPaths,
        until deadline: ContinuousClock.Instant? = nil,
        within limit: Duration = TextQuery.timeLimit
    ) async -> (hits: [SearchHit], isComplete: Bool)? {
        // The clock starts here, not at the call site: the hop to this executor must not eat the budget.
        let deadline = deadline ?? .now + limit
        // Made once for all the lines: made for each, it cost more than the matching.
        guard !query.text.isEmpty, let expression = query.expression else { return ([], true) }
        var hits: [SearchHit] = []
        var ignoredHits: [SearchHit] = []
        for line in lines {
            switch TextQuery.search(
                in: line.text,
                with: expression,
                watchingProgress: query.isRegex,
                until: deadline
            ) {
            case .found(let ranges):
                let isIgnored = ignored.contains(line.path)
                let found = ranges.map {
                    SearchHit(path: line.path, line: line.line, text: line.text, range: $0, isIgnored: isIgnored)
                }
                if isIgnored {
                    ignoredHits += found
                } else {
                    hits += found
                }
            case .broken:
                return ([], true)
            case .tooSlow:
                return query.isRegex ? nil : (hits + ignoredHits, false)
            }
        }
        return (hits + ignoredHits, true)
    }

    private func clear(_ copy: URL, for query: TextQuery) {
        self.copy = copy
        searchedQuery = query
        // Only the newest search clears: an older one still running would leave the flag set.
        isSearching = false
        hits = []
        fileCount = 0
        ignoredFileCount = 0
        error = nil
        problem = nil
        isTruncated = false
    }

    /// The file of a hit for the preview: the open tab's text if the file is open, else the disk.
    ///
    /// - Returns: Every line of the file, uncoloured; the hit's own line alone, numbered as in the file, when the
    ///   file is larger than the editor opens, cannot be read, or no longer reaches the hit's line.
    package func preview(of hit: SearchHit) async -> SearchPreview {
        guard let copy, let store else { return SearchPreview(first: hit.line, lines: [hit.text]) }
        if let open = store.tabs.first(where: { $0.copy == copy && $0.path == hit.path }), open.content == .text {
            return await Self.file(of: hit, in: open.buffer)
        }
        // A hit in a dump larger than the editor opens shows its own line, without reading the dump.
        let snapshot = try? await files.snapshot(copy.appending(path: hit.path), readingAtMost: TextFormat.maximumBytes)
        guard case .bytes(let data) = snapshot else { return SearchPreview(first: hit.line, lines: [hit.text]) }
        return await Self.file(of: hit, in: data)
    }

    /// Decodes a file and splits it into lines, off the main actor: a long file would hold up typing.
    @concurrent
    nonisolated static func file(of hit: SearchHit, in data: Data) async -> SearchPreview {
        guard let decoded = try? TextFormat.decode(data) else {
            return SearchPreview(first: hit.line, lines: [hit.text])
        }
        return lines(of: hit, in: decoded.text)
    }

    /// Splits an open tab's text into lines, off the main actor.
    @concurrent
    nonisolated static func file(of hit: SearchHit, in text: String) async -> SearchPreview {
        lines(of: hit, in: text)
    }

    private nonisolated static func lines(of hit: SearchHit, in text: String) -> SearchPreview {
        var all = FilesStore.lines(text)
        // The line break that ends the file starts no line of its own.
        if all.count > 1, all.last?.isEmpty == true { all.removeLast() }
        guard all.indices.contains(hit.line - 1) else { return SearchPreview(first: hit.line, lines: [hit.text]) }
        return SearchPreview(first: 1, lines: all)
    }

    /// Colours the lines `range` (one-based) of a preview's whole file, each worked out with the file above it,
    /// off the main actor: a line alone loses PHP's opening tag and a doc comment's start.
    ///
    /// - Returns: The colours by line number; none when the preview holds one line, not the file, its language has
    ///   no colours, or the file up to the last line is longer than the highlighter reads.
    @concurrent
    package nonisolated static func colours(
        of preview: SearchPreview,
        lines range: ClosedRange<Int>,
        path: String
    ) async -> [Int: [SyntaxToken]] {
        guard preview.first == 1, let language = SyntaxLanguage.forPath(path) else { return [:] }
        let start = max(1, range.lowerBound)
        let end = min(preview.lines.count, range.upperBound)
        guard start <= end else { return [:] }
        // Past the highlighter's limit it colours nothing: the lines keep the colours they have.
        let length = preview.lines[..<end].reduce(end - 1) { $0 + ($1 as NSString).length }
        guard length <= SyntaxHighlighter.maximumLength else { return [:] }
        let tokens = SyntaxHighlighter.tokens(ofLines: preview.lines[..<end], from: start, language: language)
        return Dictionary(uniqueKeysWithValues: zip(start...end, tokens))
    }

    /// The query's matches in the lines `range` (one-based) of a preview, off the main actor and within one time
    /// limit for all of them; lines past the limit get none.
    @concurrent
    package nonisolated static func matches(
        in preview: SearchPreview,
        lines range: ClosedRange<Int>,
        query: TextQuery
    ) async -> [Int: [NSRange]] {
        let deadline = ContinuousClock.now + TextQuery.timeLimit
        guard let expression = query.expression else { return [:] }
        var found: [Int: [NSRange]] = [:]
        let last = preview.first + preview.lines.count - 1
        guard max(range.lowerBound, preview.first) <= min(range.upperBound, last) else { return [:] }
        for number in max(range.lowerBound, preview.first)...min(range.upperBound, last) {
            guard case .found(let ranges) = TextQuery.search(
                in: preview.lines[number - preview.first],
                with: expression,
                watchingProgress: query.isRegex,
                until: deadline
            ) else { break }
            if !ranges.isEmpty { found[number] = ranges }
        }
        return found
    }

    /// Opens a hit in the editor: ↵ in its tab or in place of the active one, ⌘↵ in a new tab.
    package func open(_ hit: SearchHit, newTab: Bool) {
        guard let store, let copy else { return }
        store.open(
            hit.path,
            in: copy,
            at: .line(hit.line, column: hit.range.location, length: hit.range.length),
            mode: newTab ? .newTab : .replacingActive
        )
    }
}
