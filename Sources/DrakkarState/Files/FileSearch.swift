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

/// What Find in files needs of the files it searches.
protocol FileSearchDelegate: AnyObject {
    var tabs: [EditorDocument] { get }
    /// The file tab in front.
    var active: EditorDocument? { get }
    /// Root of the copy the tree shows.
    var copyPath: URL { get }
    var excludedFolders: ExcludedFolders { get }
    func tree(of copy: URL) -> FileTree?
    /// Folders of a copy the tree and Open file leave out: the worktrees nested in it.
    func hiddenPaths(of copy: URL) -> Set<String>
    func repositories(of copy: URL) -> [CopyRepository]
    /// Where the repositories nested in a copy start: `web/`.
    func nestedRoots(of copy: URL) -> [String]
    /// Opens a file of a copy in an editor tab.
    @discardableResult
    func open(_ path: String, in copy: URL, at place: TextReveal.Place?, mode: FileOpenMode) -> EditorDocument
}

@MainActor
protocol FileSearchProject: AnyObject {
    var model: ProjectModel { get }
    var workspaceGroups: [WorkspaceGroup] { get }
}

extension ProjectStore: FileSearchProject {
    var workspaceGroups: [WorkspaceGroup] { groups.workspaceGroups }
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
    /// Number of those files git ignores or Find in files leaves out by default.
    package internal(set) var ignoredFileCount = 0
    /// The index of the first hit in a generated or service file, after which the list says "Other files"; `nil`
    /// when there is none, or no hit before it.
    package internal(set) var otherFilesStart: Int?
    package internal(set) var isSearching = false
    /// The pass running while ``isSearching``: the files git knows, then the ones it ignores; `nil` between searches.
    package internal(set) var pass: SearchPass?
    /// True once a search has run ``loadingDelay`` without its hits: the panel says it is searching.
    package internal(set) var showsLoading = false
    /// The index of the first hit the ignored files added after the others came, for the list to light them a
    /// moment; it trails ``appendedCount``.
    package internal(set) var appendedStart: Int?
    /// Counts the times hits of ignored files were added, so the same index lights them again in a later search.
    package internal(set) var appendedCount = 0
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

    @ObservationIgnored weak var delegate: (any FileSearchDelegate)?
    /// The project searched; the search does not keep it alive.
    @ObservationIgnored private(set) weak var project: (any FileSearchProject)?
    @ObservationIgnored var files: any ProjectFiles
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    /// Counts searches started, so a slower earlier one never shows its hits over a later one.
    @ObservationIgnored private var runs = 0

    /// Lines git returns at most; a search past it is too broad to read anyway.
    static let lineLimit = 2000

    init(files: any ProjectFiles, project: any FileSearchProject) {
        self.files = files
        self.project = project
    }

    /// The copy the search runs in: the active tab's, else the tree's.
    package var searchedCopy: URL? {
        delegate.map { $0.active?.copy ?? $0.copyPath }
    }

    /// The pause after a keystroke before the search runs: a search of an ordinary project takes about as long, and
    /// each keystroke cancels the one before, its git with it.
    static let typingPause = Duration.milliseconds(80)

    /// How long a search runs without hits before the panel says it is searching: a quick one does not flicker.
    static let loadingDelay = Duration.milliseconds(150)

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
        guard let delegate, let copy = searchedCopy else { return }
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
        let request = request(for: query)
        isSearching = true
        pass = .visible
        sayLoading(after: current)
        // Only the newest search says when searching is over.
        defer { if current == runs { finish() } }
        let lines: [GrepLine]
        do {
            lines = try await searchProjects(request, in: copy, limit: Self.lineLimit)
        } catch is CancellationError {
            return
        } catch {
            guard current == runs else { return }
            clear(copy, for: query)
            self.error = FilesStore.describe(error)
            return
        }
        let ignored = delegate.tree(of: copy)?.ignored ?? IgnoredPaths([])
        // The file in the editor, whose neighbours come first in each kind of file.
        let near = delegate.active.flatMap { $0.copy == copy ? $0.path : nil }
        let found = await Self.hits(in: lines, query: query, ignored: ignored, near: near, within: timeLimit)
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
        show(found.hits)
        isTruncated = lines.count >= Self.lineLimit || !found.isComplete
        let run = SearchRun(number: current, request: request, query: query, copy: copy, ignored: ignored, near: near)
        await addIgnored(run, after: lines)
    }

    /// The query as git takes it, for the first pass.
    private func request(for query: TextQuery) -> TextSearchRequest {
        let folder: String? = if case .folder(let folder) = scope { folder } else { nil }
        return TextSearchRequest(
            pattern: query.text,
            matchCase: query.matchCase,
            wholeWords: query.wholeWords,
            isRegex: query.isRegex,
            folder: folder,
            mask: mask,
            includesExcluded: searchesExcluded,
            excluded: excludedFolders,
            pass: .visible
        )
    }

    /// What the second pass of a search runs with, as the first ran.
    private struct SearchRun {
        /// The search's place in ``runs``.
        var number: Int
        var request: TextSearchRequest
        var query: TextQuery
        var copy: URL
        var ignored: IgnoredPaths
        /// The file in the editor, whose neighbours come first.
        var near: String?
    }

    /// Runs the second pass, over the files git ignores, and adds its hits under the others, `lines` being what the
    /// first found; in a big project git reads those files for seconds, and the others show by then.
    private func addIgnored(_ run: SearchRun, after lines: [GrepLine]) async {
        guard !isTruncated, delegate != nil else { return }
        pass = .ignored
        var request = run.request
        request.pass = .ignored
        let more: [GrepLine]
        do {
            more = try await searchProjects(request, in: run.copy, limit: Self.lineLimit - lines.count)
        } catch {
            // The hits shown stand; a failure of the ignored files says nothing over them.
            return
        }
        let seen = Set(lines.map(\.path))
        let added = more.filter { !seen.contains($0.path) }
        let extra = await Self.hits(
            in: added,
            query: run.query,
            ignored: run.ignored,
            near: run.near,
            within: timeLimit
        )
        // Re-check after await: a newer search may have started.
        guard !Task.isCancelled, run.number == runs, let extra, !extra.hits.isEmpty else { return }
        appendedStart = hits.count
        appendedCount += 1
        // Each is a file git ignores, though the tree may not have listed it yet.
        show(
            hits
                + extra.hits.map { hit in
                    var marked = hit
                    marked.isIgnored = true
                    return marked
                }
        )
        isTruncated = lines.count + more.count >= Self.lineLimit || !extra.isComplete
    }

    /// Shows `found`, which go after "Other files" when the ignored files add theirs: the rows never move.
    private func show(_ found: [SearchHit]) {
        hits = found
        otherFilesStart = Self.otherFilesStart(in: found)
        fileCount = Set(found.map(\.path)).count
        ignoredFileCount = Set(found.filter(\.isIgnored).map(\.path)).count
    }

    /// Says the search is running once it has run ``loadingDelay`` without being replaced or ending.
    private func sayLoading(after run: Int) {
        showsLoading = false
        loadingTask?.cancel()
        loadingTask = Task { [weak self] in
            try? await Task.sleep(for: Self.loadingDelay)
            // Re-check after await: the search may have ended or another started.
            guard !Task.isCancelled, let self, run == self.runs, self.isSearching else { return }
            self.showsLoading = true
        }
    }

    /// Ends the newest search: nothing runs or says it is searching.
    private func finish() {
        isSearching = false
        pass = nil
        showsLoading = false
        loadingTask?.cancel()
        loadingTask = nil
    }

    /// The folders the project leaves out, which the search skips unless ``searchesExcluded``.
    package var excludedFolders: ExcludedFolders {
        delegate?.excludedFolders ?? .standard
    }

    /// True when the search also reads the excluded folders: the box is ticked, or the scope is an excluded
    /// folder, which holds nothing else, counted from the copy's root or from the project that holds it.
    package var searchesExcluded: Bool {
        guard !includesExcluded else { return true }
        guard case .folder(let folder) = scope else { return false }
        // Each project of a folder of several is searched with exclusions from its own root: `web/build`.
        let roots = searchedCopy.flatMap { copy in delegate?.nestedRoots(of: copy) } ?? []
        return excludedFolders.isExcluded(folder + "/", roots: roots)
    }

    /// One hit per match: git finds the lines, the query finds the matches in each.
    ///
    /// The hits come by the kind of their file (``SearchFileKind``), in each kind those in ignored files after the
    /// others, then the files nearer to `near` first, then by path; a file's own in their order. Runs off the main
    /// actor; the query gives up at `deadline`, by default `limit` after the work starts.
    ///
    /// - Parameters:
    ///   - lines: The lines git found.
    ///   - query: The query.
    ///   - ignored: The files git ignores.
    ///   - near: The file open in the editor, relative to the searched copy; `nil` for none.
    ///   - deadline: When the query gives up; `limit` after the work starts by default.
    ///   - limit: The time the query may take.
    /// - Returns: The hits, incomplete when plain text ran past `deadline` on very long lines; `nil` when a
    ///   regular expression did, as the expression is to blame.
    @concurrent
    static func hits(
        in lines: [GrepLine],
        query: TextQuery,
        ignored: IgnoredPaths,
        near: String? = nil,
        until deadline: ContinuousClock.Instant? = nil,
        within limit: Duration = TextQuery.timeLimit
    ) async -> (hits: [SearchHit], isComplete: Bool)? {
        // The clock starts here, not at the call site: the hop to this executor must not eat the budget.
        let deadline = deadline ?? .now + limit
        // Made once for all the lines: made for each, it cost more than the matching.
        guard !query.text.isEmpty, let expression = query.expression else { return ([], true) }
        var hits: [SearchHit] = []
        var isComplete = true
        lines: for line in lines {
            switch TextQuery.search(
                in: line.text,
                with: expression,
                watchingProgress: query.isRegex,
                until: deadline
            ) {
            case .found(let ranges):
                // A file Find in files leaves out by default counts with the ignored ones when it is searched.
                let isIgnored = ignored.contains(line.path) || SearchFileTable.isExcluded(line.path)
                hits += ranges.map {
                    SearchHit(path: line.path, line: line.line, text: line.text, range: $0, isIgnored: isIgnored)
                }
            case .broken:
                return ([], true)
            case .tooSlow:
                guard !query.isRegex else { return nil }
                isComplete = false
                break lines
            }
        }
        return (ranked(hits, near: near), isComplete)
    }

    /// Orders hits by the kind of their file, ignored files after the others in each, the files nearer to `near`
    /// first, then by path; a file's hits keep their order.
    nonisolated static func ranked(_ hits: [SearchHit], near: String?) -> [SearchHit] {
        struct Rank: Comparable {
            var kind: SearchFileKind
            var isIgnored: Bool
            var distance: Int
            var path: String

            static func < (lhs: Rank, rhs: Rank) -> Bool {
                if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
                if lhs.isIgnored != rhs.isIgnored { return !lhs.isIgnored }
                if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
                return lhs.path < rhs.path
            }
        }
        // Worked out once per file: a broad search finds thousands of hits in a few hundred files.
        var ranks: [String: Rank] = [:]
        let ranked = hits.enumerated().map { offset, hit in
            let rank =
                ranks[hit.path]
                ?? Rank(
                    kind: SearchFileKind.of(hit.path),
                    isIgnored: hit.isIgnored,
                    distance: near.map { SearchDistance.between($0, hit.path) } ?? 0,
                    path: hit.path
                )
            ranks[hit.path] = rank
            return (offset: offset, rank: rank, hit: hit)
        }
        return ranked.sorted { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.offset < rhs.offset : lhs.rank < rhs.rank
        }.map(\.hit)
    }

    /// The index of the first hit in a generated or service file, if a hit of another kind comes before it.
    nonisolated static func otherFilesStart(in hits: [SearchHit]) -> Int? {
        guard let first = hits.firstIndex(where: { SearchFileKind.of($0.path) == .generated }), first > 0 else {
            return nil
        }
        return first
    }

    private func clear(_ copy: URL, for query: TextQuery) {
        self.copy = copy
        searchedQuery = query
        // Only the newest search clears: an older one still running would leave the flag set.
        finish()
        hits = []
        otherFilesStart = nil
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
        guard let copy, let delegate else { return SearchPreview(first: hit.line, lines: [hit.text]) }
        if let open = delegate.tabs.first(where: { $0.copy == copy && $0.path == hit.path }), open.content == .text {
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
            let outcome = TextQuery.search(
                in: preview.lines[number - preview.first],
                with: expression,
                watchingProgress: query.isRegex,
                until: deadline
            )
            guard case .found(let ranges) = outcome else { break }
            if !ranges.isEmpty { found[number] = ranges }
        }
        return found
    }

    /// Opens a hit in the editor: ↵ in its tab or in place of the active one, ⌘↵ in a new tab.
    package func open(_ hit: SearchHit, newTab: Bool) {
        guard let delegate, let copy else { return }
        delegate.open(
            hit.path,
            in: copy,
            at: .line(hit.line, column: hit.range.location, length: hit.range.length),
            mode: newTab ? .newTab : .replacingActive
        )
    }
}
