import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the changes of a copy need of the review they are read for.
@MainActor
protocol ReviewChangesDelegate: AnyObject {
    var project: (any ReviewStoreProject)? { get }
    /// The services of the place's machine, serving its project.
    var services: ReviewServices? { get }
    var memory: ReviewCopyMemory { get }
    var notebook: ReviewNotebook { get }
    /// True while the place Review shows is on a server that does not answer.
    var isPlaceOffline: Bool { get }
    /// The branch workspaces merge into: the main checkout's.
    var mainBranch: String { get }
    /// The files of `changes` open in tabs: their lines are read with them.
    func openPaths(of changes: ReviewChanges) -> Set<String>
    func copyFacts(of workspace: WorkspaceModel, base: String) async throws -> CopyFacts
    func findBase(of workspace: WorkspaceModel, branch: String?) async -> ReviewBase?
    func readDefaultBranch(in root: URL, branch: String?) async -> (name: String?, isGuessed: Bool)
    func uncommittedCount(in target: MergeTarget) async throws -> Int
    func refusal(into target: MergeTarget, uncommitted: Int) -> MergeRefusal?
    func commitPlace(of commit: Commit, in workspace: WorkspaceModel) -> CopyProject
    func branchEnded(_ changes: ReviewChanges, isGone: Bool)
}

/// The changes of one copy, or of one commit or another branch in it, as Review read them: the list the Changes panel
/// shows, and the diffs of the files open in tabs.
///
/// The panel's target and the tabs each point at one: picking another target leaves the changes the tabs show.
@MainActor
@Observable
package final class ReviewChanges {
    package let copy: WorkspaceModel
    /// The commit shown in place of the copy's own changes, `nil` for these.
    let openCommit: OpenCommit?
    package let branch: ReviewedBranch?
    var folderBranch: String?
    private(set) var folderBranchNow: String?
    @ObservationIgnored var hasEnded = false
    /// Every changed file read: of all its projects in a copy of several repositories.
    package internal(set) var allFiles: [ReviewFile] = []
    package internal(set) var isLoading = false
    /// Why the changes could not be read.
    package internal(set) var loadError: String?
    /// What was read of each project of a copy of a folder of several repositories, in the copy's order; empty for a
    /// copy of one repository.
    package internal(set) var projects: [ReviewProjectSlice] = []
    /// The changed agent files (SYNCED FILES under CHANGED FILES), with what the base did to the same files; empty for
    /// the main checkout and for copies whose agent files are not synced.
    package internal(set) var agentFiles = ReviewAgentFiles()
    /// Diffs and lines of ``agentFiles``, by path.
    @ObservationIgnored var agentDiffs: [String: (diff: FileDiff, lines: [String]?)] = [:]
    /// Branch, upstream and commits of the copy.
    package internal(set) var facts: CopyFacts?
    /// What the changes shown, or being read, are compared with.
    package internal(set) var comparison: ReviewComparison
    /// The base found for the copy's branch; `nil` until it is read, or when the branch has none.
    package internal(set) var foundBase: ReviewBase?
    package internal(set) var commitsAhead = 0
    package internal(set) var baseAhead = 0
    /// Why Merge of the copy cannot run now, as its last read found.
    ///
    /// Its parent workspace holds uncommitted changes; the panel and its menu say so before the dialog opens.
    package internal(set) var mergeRefusal: MergeRefusal?
    /// The files open in tabs, by path, as they were read last.
    private(set) var shown: [String: ReviewSelection] = [:]
    /// The files whose lines are being read.
    private(set) var reading: Set<String> = []
    @ObservationIgnored private var reads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var diffs: [String: FileDiff] = [:]
    /// Lines of files read for the diff, by path: new files, files in tabs and files with notes.
    @ObservationIgnored var fileLines: [String: [String]] = [:]
    /// Files asked for while the changes were read: the group of each opens once they are in.
    @ObservationIgnored private var asked: Set<String> = []
    /// True once a commit is read: a reload has nothing new to read.
    @ObservationIgnored var isCommitRead = false
    @ObservationIgnored var branchSpan: (fork: String, tip: String)?
    /// What git last saw of the copy when its changes were read (``reloadWhenChanged()``).
    @ObservationIgnored private var seen: [Int]?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored weak var delegate: (any ReviewChangesDelegate)?

    init(
        copy: WorkspaceModel,
        commit: OpenCommit?,
        branch: ReviewedBranch? = nil,
        delegate: any ReviewChangesDelegate
    ) {
        self.copy = copy
        openCommit = commit
        self.branch = branch
        self.delegate = delegate
        let key = PathKey.normalized(copy.path)
        foundBase = delegate.memory.foundBases[key]
        comparison =
            commit.map { .commit($0.commit) } ?? branch.map { .branch($0) }
            ?? delegate.memory.comparisons[key] ?? .initial(kind: copy.kind)
    }

    var key: String { PathKey.normalized(copy.path) }

    /// The commit whose changes these are, `nil` for the copy's own.
    package var commit: Commit? { openCommit?.commit }

    /// Where the notes on these changes are.
    package var notesPlace: ReviewNotesPlace {
        guard commit != nil || branch != nil else { return ReviewNotesPlace(copy: copy) }
        let repository =
            commit.flatMap { delegate?.commitPlace(of: $0, in: copy) }
            ?? branch.flatMap { branch in places.first { $0.prefix == branch.project } }
        return ReviewNotesPlace(
            copy: copy,
            commit: commit,
            branch: branch,
            repository: repository,
            folderBranch: folderBranchNow ?? folderBranch
        )
    }

    private var hasUnsentNotes: Bool { delegate?.notebook.hasUnsent(at: notesPlace) ?? false }

    var isKeptForItsNotes: Bool { hasEnded && hasUnsentNotes }

    func read(folderOn branch: String?) {
        if folderBranchNow != branch { folderBranchNow = branch }
    }

    func stayForNotes() -> Bool {
        hasEnded = hasUnsentNotes
        return hasEnded
    }

    private var revision: String? { commit?.hash ?? branchSpan?.tip }

    // MARK: - Files

    /// The changed files Review shows: the copy's, or in a copy of several repositories those of the project picked in
    /// the panel.
    package var files: [ReviewFile] {
        guard let prefix = shownProject else { return allFiles }
        return allFiles.filter { $0.projectPrefix == prefix }
    }

    /// The UNVERSIONED groups that show their files (``ReviewTreeRow/unversionedGroup``).
    package var openUnversioned: Set<String> {
        delegate?.memory.unversionedFolds[key] ?? []
    }

    /// Opens or closes the UNVERSIONED group `group`: the prefix of the project picked among several, else empty; the
    /// copy keeps it while Drakkar runs.
    package func setUnversionedOpen(_ isOpen: Bool, group: String = "") {
        guard openUnversioned.contains(group) != isOpen else { return }
        delegate?.memory.setUnversionedOpen(isOpen, group: group, in: key)
    }

    /// The UNVERSIONED group the untracked `file` is in, as ``openUnversioned`` names it: of the project picked among
    /// several, else the one group of the copy.
    private func unversionedGroup(of file: ReviewFile) -> String {
        shownProject != nil ? file.projectPrefix : ""
    }

    /// True when SYNCED FILES lists its files: opened by the user, or the copy's only changes, with no CHANGED FILES to
    /// show instead (then the section does not fold).
    package var isAgentFilesOpen: Bool {
        // The fold first: read on every render, so a fold made while it is forced open still redraws.
        delegate?.memory.agentFilesFolds.isOpen(in: key) == true || files.allSatisfy(\.isKeptForNotes)
    }

    /// Opens or closes SYNCED FILES; the copy keeps it while Drakkar runs.
    package func setAgentFilesOpen(_ isOpen: Bool) {
        delegate?.memory.setAgentFilesOpen(isOpen, in: key)
    }

    /// The files CHANGED FILES shows, in its order: the untracked ones only while their group is open.
    package var shownFiles: [ReviewFile] {
        let open = openUnversioned
        return files.filter { $0.kind != .untracked || open.contains(unversionedGroup(of: $0)) }
    }

    /// The file `offset` places from `path` among the shown files (next or previous file), `nil` past an end.
    package func file(_ offset: Int, from path: String) -> String? {
        let shown = shownFiles
        guard let index = shown.firstIndex(where: { $0.path == path }), shown.indices.contains(index + offset)
        else { return nil }
        return shown[index + offset].path
    }

    /// True when the file at `path` can show for a definition: it is changed in the copy's own changes and still there.
    package func showsForDefinition(_ path: String) -> Bool {
        // A file of another project than the one picked shows too: opening it picks its project.
        !comparison.isReadOnly && allFiles.contains { $0.path == path && $0.kind != .deleted }
    }

    // MARK: - Files in tabs

    /// The file at `path` as its tab shows it; `nil` until it is read, and once it is not among the changes.
    package func selection(of path: String) -> ReviewSelection? {
        shown[path]
    }

    /// True while a tab of the file at `path` has nothing to say yet: the changes or its lines are being read.
    package func isReading(_ path: String) -> Bool {
        isLoading || reading.contains(path)
    }

    /// Reads the file at `path` for its tab.
    ///
    /// An untracked one opens the UNVERSIONED group and an agent file SYNCED
    /// FILES, as a link or a note leading to it does.
    func open(_ path: String) {
        guard !isLoading else {
            asked.insert(path)
            if diffs[path] != nil || agentFiles.file(path) != nil { read(path) }
            return
        }
        reveal(path)
        read(path)
    }

    /// Opens the project and the group the file at `path` is listed in.
    private func reveal(_ path: String) {
        if let file = allFiles.first(where: { $0.path == path }) {
            showProject(of: file)
            if file.kind == .untracked { setUnversionedOpen(true, group: unversionedGroup(of: file)) }
        } else if agentFiles.file(path) != nil {
            setAgentFilesOpen(true)
        }
    }

    /// Takes the files the changes hold now into their tabs, after a read; a file no tab shows is forgotten.
    func readOpenFiles() {
        let open = delegate?.openPaths(of: self) ?? []
        for path in Set(shown.keys).union(reads.keys).subtracting(open) { forgetFile(path) }
        for path in asked { reveal(path) }
        asked = []
        for path in open { read(path) }
    }

    private func forgetFile(_ path: String) {
        reads.removeValue(forKey: path)?.cancel()
        if reading.contains(path) { reading.remove(path) }
        if shown[path] != nil { shown[path] = nil }
    }

    private func read(_ path: String) {
        guard let file = allFiles.first(where: { $0.path == path }), let diff = diffs[path] else {
            forgetFile(path)
            if let file = agentFiles.file(path), let read = agentDiffs[path] {
                shown[path] = ReviewSelection(file: file, diff: read.diff, newFileLines: read.lines)
            }
            return
        }
        reads.removeValue(forKey: path)?.cancel()
        let showsPictures = ReviewStore.showsPictures(file)
        if !showsPictures, let lines = fileLines[path] ?? (file.kind == .deleted ? [] : nil) {
            reading.remove(path)
            shown[path] = ReviewSelection(file: file, diff: diff, newFileLines: lines, commit: revision)
            return
        }
        reading.insert(path)
        let revision = revision
        reads[path] = Task { [weak self] in
            guard let self else { return }
            let isText = file.unreadable == nil
            let lines =
                if let revision { await readLines(path, at: revision, isText: isText) } else {
                    await readLines(path, isText: isText)
                }
            let pictures = showsPictures ? await readPictures(of: file) : nil
            guard !Task.isCancelled else { return }
            reads[path] = nil
            reading.remove(path)
            if let lines { fileLines[path] = lines }
            shown[path] = ReviewSelection(
                file: file,
                diff: diff,
                newFileLines: lines,
                commit: revision,
                pictures: pictures
            )
        }
    }

    // MARK: - Reading

    /// Drops the list, as the copy is compared with something else; the tabs keep what they show until it is read.
    func clear() {
        allFiles = []
        diffs = [:]
        fileLines = [:]
        commitsAhead = 0
        baseAhead = 0
    }

    /// Reads the changes again; the files in tabs stay while they are still changed.
    package func reload() {
        guard !isCommitRead else { return }
        seen = signature
        loadTask?.cancel()
        isLoading = true
        // A copy of a folder of several repositories is read a project at a time.
        let places = comparison.isReadOnly ? [] : self.places
        loadTask = Task { [weak self] in
            guard let self else { return }
            if let commit {
                await loadCommit(commit)
            } else if let branch {
                await loadBranch(branch)
            } else if places.isEmpty {
                await load()
            } else {
                await loadProjects(places)
            }
        }
    }

    /// Ends the reads under way: nothing shows these changes any more.
    func stopReading() {
        loadTask?.cancel()
        reads.values.forEach { $0.cancel() }
        reads = [:]
        reading = []
        isLoading = false
    }

    /// Reads the changes again after git saw the copy change since they were read.
    ///
    /// What shows them calls it, so changes nobody sees wait until they are on screen.
    package func reloadWhenChanged() {
        guard commit == nil, seen != signature || hasEnded && !isLoading && !hasUnsentNotes else { return }
        reload()
    }

    private var signature: [Int] {
        let uncommitted = copy.isMain ? delegate?.project?.reviewGit.uncommittedCount : copy.uncommittedCount
        // The projects of a folder of several change in their own stores.
        return [
            copy.gitRevision, copy.additions, copy.deletions, uncommitted ?? -1, copy.isMerged ? 1 : 0,
            // A carry or a check of the agent files changes what SYNCED FILES lists.
            copy.syncsAgentFiles ? 1 : 0, copy.agentFileConflicts.count,
        ] + projectsSignature + refsSignature
    }

    private var refsSignature: [Int] {
        guard let branch, let project = delegate?.project else { return [] }
        let place = places.first { $0.prefix == branch.project }
        let git = place.flatMap(project.reviewedRepository(of:))?.reviewGit ?? project.reviewGit
        return [git.refsRevision]
    }
}
