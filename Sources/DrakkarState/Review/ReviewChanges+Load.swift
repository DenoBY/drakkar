import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What one read of a project of a copy of several found.
private struct ProjectRead {
    var slice: ReviewProjectSlice
    /// The project's diffs, their paths from the copy's folder.
    var diffs: [FileDiff]
    /// Lines of its new files, by path.
    var lines: [String: [String]]
}

extension ReviewChanges {
    /// What a read of the copy's agent files found: the section and each file's diff and lines.
    struct AgentFilesRead {
        var section: ReviewAgentFiles
        var diffs: [String: (diff: FileDiff, lines: [String]?)]
    }

    func load() async {
        guard let delegate, let project = delegate.project else { return }
        let git = project.services.git
        let (memory, notebook) = (delegate.memory, delegate.notebook)
        // The notes kept from the last launch are checked against the files this load reads.
        await notebook.notesReady()
        do {
            var facts = try await delegate.copyFacts(of: copy, base: delegate.mainBranch)
            // Worktrees nested in the copy show up as untracked folders; they are not its work.
            facts.status = facts.status.excluding(nested: project.nestedWorktrees(in: copy.path))
            let base = await delegate.findBase(of: copy, branch: facts.branch)
            let compared = memory.pickedBases[ReviewStore.branchKey(copy)] ?? base?.name
            let comparison =
                compared == nil ? .uncommitted : (memory.comparisons[key] ?? .initial(kind: copy.kind))
            let diffBase = comparison == .sinceBase ? compared : nil
            let target: DiffTarget = diffBase.map { .sinceMergeBase(base: $0) } ?? .workingTree
            var found = try await git.diff(target, paths: [], contextLines: ReviewStore.contextLines, in: copy.path)
            var ahead = 0
            if let diffBase { ahead = try await git.commitCount("\(diffBase)..HEAD", in: copy.path) }
            let into = project.mergeTarget(of: copy)
            // Unread counts as clean: the dialog reads the parent again before merging.
            let parentUncommitted = into.isParent ? (try? await delegate.uncommittedCount(in: into)) ?? 0 : 0
            // Lines of new files are read once here; opening one later does not read it again.
            var lines: [String: [String]] = [:]
            for change in facts.status.changes where change.kind == .untracked && !NoisePaths.isNoise(change.path) {
                // A newer read replaced this one: the rest of the new files are its to read.
                guard !Task.isCancelled else { return }
                let untracked = await untrackedDiff(change.path)
                found.append(untracked.diff)
                lines[change.path] = untracked.lines
            }
            var agent: AgentFilesRead?
            // SYNCED FILES is a workspace's: an agent's copy carries its files with its merge, unlisted.
            if copy.syncsAgentFiles, project.workspaces.contains(where: { $0 === copy }) {
                agent = await readAgentFiles()
            }
            let noted = await notebook.readNotedFiles(in: copy, found: found, read: lines, agent: agent)
            lines.merge(noted.lines) { read, _ in read }
            let keptForNotes = notebook.keptForNotes(
                at: notesPlace,
                found: found,
                agent: agent,
                unreadable: noted.unreadable
            )
            found += keptForNotes
            var baseAhead = 0
            if let diffBase, found.isEmpty, agent?.section.isEmpty != false {
                baseAhead = try await git.commitCount("HEAD..\(diffBase)", in: copy.path)
            }
            let anchored = await notebook.anchoredNotes(
                at: notesPlace,
                found: found,
                lines: lines,
                agent: agent,
                previous: fileLines
            )
            // Re-check after await: a newer read may have replaced this one.
            guard !Task.isCancelled else { return }
            memory.foundBases[key] = base
            foundBase = base
            self.comparison = comparison
            commitsAhead = ahead
            self.baseAhead = baseAhead
            mergeRefusal = delegate.refusal(into: into, uncommitted: parentUncommitted)
            if agent != nil || agentFiles != ReviewAgentFiles() { take(agent) }
            // Before the files show: the diff puts each note under the line it moved to.
            notebook.take(anchored, at: notesPlace)
            apply(found, lines: lines, facts: facts, keptForNotes: Set(keptForNotes.map(\.change.path)))
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: any Error) {
        guard !Task.isCancelled else { return }
        isLoading = false
        // The server does not answer: Review keeps the last known changes until it does.
        if !files.isEmpty, delegate?.isPlaceOffline == true || ReviewStore.isOffline(error) { return }
        ReviewStore.log.error("Review failed to read changes", error: error)
        loadError = ErrorText.of(error)
    }

    /// Reads the changes of every project of the copy, then shows them as one list.
    func loadProjects(_ places: [CopyProject]) async {
        guard let delegate else { return }
        let (memory, notebook) = (delegate.memory, delegate.notebook)
        await notebook.notesReady()
        do {
            let wanted = memory.comparisons[key] ?? .initial(kind: copy.kind)
            var slices: [ReviewProjectSlice] = []
            var found: [FileDiff] = []
            var lines: [String: [String]] = [:]
            for place in places {
                let read = try await readProject(place, among: places, comparison: wanted)
                // A newer read replaced this one.
                guard !Task.isCancelled else { return }
                slices.append(read.slice)
                found += read.diffs
                lines.merge(read.lines) { first, _ in first }
            }
            let comparison = slices.contains { $0.compareBase != nil } ? wanted : .uncommitted
            let noted = await notebook.readNotedFiles(in: copy, found: found, read: lines, agent: nil)
            lines.merge(noted.lines) { read, _ in read }
            let keptForNotes = notebook.keptForNotes(
                at: notesPlace,
                found: found,
                agent: nil,
                unreadable: noted.unreadable
            )
            found += keptForNotes
            let anchored = await notebook.anchoredNotes(
                at: notesPlace,
                found: found,
                lines: lines,
                agent: nil,
                previous: fileLines
            )
            // Re-check after await: a newer read may have replaced this one.
            guard !Task.isCancelled else { return }
            projects = slices
            self.comparison = comparison
            takeShownProject()
            mergeRefusal = nil
            if agentFiles != ReviewAgentFiles() { take(nil) }
            notebook.take(anchored, at: notesPlace)
            apply(found, lines: lines, facts: nil, keptForNotes: Set(keptForNotes.map(\.change.path)))
        } catch {
            fail(error)
        }
    }

    /// Reads one project of the copy: its status, base and diff, and the lines of its new files.
    ///
    /// - Returns: What was read, the diffs' paths from the copy's folder.
    private func readProject(
        _ place: CopyProject,
        among places: [CopyProject],
        comparison: ReviewComparison
    ) async throws -> ProjectRead {
        guard let delegate, let project = delegate.project else { throw CancellationError() }
        let git = project.services.git
        let status = try await project.status(of: place, in: copy, among: places)
        // Where its Merge goes: its main checkout's branch, or a child's parent workspace's; a subagent's copy
        // goes into the workspace's branch it was made from.
        let member =
            copy.isMain
            ? nil : project.groupMembers(of: copy).first { $0.place == place && $0.worktree.isWorkspace }
        let mergeBranch =
            member.map { $0.store.mergeTarget(of: $0.worktree).branch }
            ?? place.base ?? project.reviewedRepository(of: place)?.main.branch ?? "HEAD"
        var commits: [Commit] = []
        if !copy.isMain, let branch = status.branch {
            commits = try await git.log(LogQuery(scope: .revisions(["\(mergeBranch)..\(branch)"])), in: place.root)
        }
        let base = await findBase(of: place, isMain: copy.isMain, branch: status.branch)
        let compared =
            delegate.memory.pickedBases[ReviewStore.branchKey(of: place, branch: status.branch)] ?? base?.name
        let diffBase = comparison == .sinceBase ? compared : nil
        let target: DiffTarget = diffBase.map { .sinceMergeBase(base: $0) } ?? .workingTree
        let read = try await git.diff(target, paths: [], contextLines: ReviewStore.contextLines, in: place.folder)
        var diffs = place.own(read, among: places, change: \.change).map { diff in
            var diff = diff
            diff.change = place.prefixed(diff.change)
            return diff
        }
        var ahead = 0
        if let diffBase { ahead = try await git.commitCount("\(diffBase)..HEAD", in: place.folder) }
        var baseAhead = 0
        var lines: [String: [String]] = [:]
        for change in status.changes where change.kind == .untracked && !NoisePaths.isNoise(change.path) {
            guard !Task.isCancelled else { break }
            let path = place.prefix + change.path
            // Read from the copy's folder, which holds the project's folder under its name.
            let untracked = await untrackedDiff(path)
            diffs.append(untracked.diff)
            lines[path] = untracked.lines
        }
        if let diffBase, diffs.isEmpty {
            baseAhead = try await git.commitCount("HEAD..\(diffBase)", in: place.folder)
        }
        let slice = ReviewProjectSlice(
            project: place,
            facts: CopyFacts(status: status, commits: commits),
            foundBase: base,
            compareBase: compared,
            commitsAhead: ahead,
            baseAhead: baseAhead,
            mergeBranch: mergeBranch
        )
        return ProjectRead(slice: slice, diffs: diffs, lines: lines)
    }

    /// Finds the base of a project's branch as ``findBase(of:branch:)`` does for a copy of one, from the
    /// project's own repository: the ref its worktree was made from, its main checkout's
    /// branch and origin's default branch.
    private func findBase(of place: CopyProject, isMain: Bool, branch: String?) async -> ReviewBase? {
        guard let delegate, let project = delegate.project else { return nil }
        let store = project.reviewedRepository(of: place)
        let refs = await store?.reviewGit.branchRefs() ?? []
        let defaultBranch = await delegate.readDefaultBranch(in: place.root, branch: branch)
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: isMain,
            parent: nil,
            defaultBranch: defaultBranch.name,
            defaultBranchIsGuessed: defaultBranch.isGuessed,
            mainBranch: store?.main.branch,
            workspaceBase: place.base,
            branches: Set(refs.filter { $0.kind != .tag }.map(\.name))
        )
        return lookup.base(remote: ReviewStore.remote)
    }

    func loadCommit(_ commit: Commit) async {
        guard let delegate, let project = delegate.project else { return }
        let place = delegate.commitPlace(of: commit, in: copy)
        do {
            let found = try await project.services.git.diff(
                openCommit?.parent.map { .commitAgainst(commit.hash, parent: $0) } ?? .commit(commit.hash),
                paths: [],
                contextLines: ReviewStore.contextLines,
                in: place.folder
            )
            .map { diff in
                var diff = diff
                diff.change = place.prefixed(diff.change)
                return diff
            }
            guard !Task.isCancelled else { return }
            apply(found, lines: [:], facts: nil, keptForNotes: [])
            isCommitRead = true
        } catch {
            guard !Task.isCancelled else { return }
            ReviewStore.log.error("Review failed to read a commit", error: error)
            loadError = ErrorText.of(error)
            isLoading = false
        }
    }

    func loadBranch(_ branch: ReviewedBranch) async {
        guard let delegate, let project = delegate.project else { return }
        let git = project.services.git
        let place = places.first { $0.prefix == branch.project }
        let folder = place?.folder ?? copy.path
        do {
            let onBranch = try await git.status(in: folder).branch
            let tip = try await git.revision(branch.name, in: folder)
            guard !Task.isCancelled else { return }
            read(folderOn: onBranch)
            guard let tip, onBranch == folderBranch ?? onBranch else {
                isLoading = false
                // The folder on a third branch can still be compared with this one, its notes in reach.
                if tip == nil || onBranch == branch.name, stayForNotes() {
                    if branchSpan == nil { loadError = "\(branch.shownName) is gone. Its notes can still be sent." }
                    return readOpenFiles()
                }
                return delegate.branchEnded(self, isGone: tip == nil)
            }
            if folderBranch == nil { folderBranch = onBranch }
            hasEnded = false
            try await readDiff(of: branch, tip: tip, in: place)
        } catch {
            fail(error)
        }
    }

    private func readDiff(of branch: ReviewedBranch, tip: String, in place: CopyProject?) async throws {
        guard let delegate, let project = delegate.project else { return }
        let (git, notebook) = (project.services.git, delegate.notebook)
        let folder = place?.folder ?? copy.path
        guard let fork = try await git.mergeBase("HEAD", tip, in: folder) else {
            guard !Task.isCancelled else { return }
            return showUnrelated(branch)
        }
        if let branchSpan, branchSpan == (fork, tip), loadError == nil {
            guard !Task.isCancelled else { return }
            isLoading = false
            return readOpenFiles()
        }
        var found = try await git.diff(
            .commitAgainst(tip, parent: fork),
            paths: [],
            contextLines: ReviewStore.contextLines,
            in: folder
        )
        if let place {
            found = found.map { diff in
                var diff = diff
                diff.change = place.prefixed(diff.change)
                return diff
            }
        }
        let ahead = try await git.commitCount("HEAD..\(tip)", in: folder)
        let lines = await readNotedLines(found, at: tip)
        let keptForNotes = notebook.keptForNotes(at: notesPlace, found: found, agent: nil, unreadable: [:])
        found += keptForNotes
        let anchored = await notebook.anchoredNotes(
            at: notesPlace,
            found: found,
            lines: lines,
            agent: nil,
            previous: fileLines
        )
        guard !Task.isCancelled else { return }
        branchSpan = (fork, tip)
        commitsAhead = ahead
        notebook.take(anchored, at: notesPlace)
        apply(found, lines: lines, facts: nil, keptForNotes: Set(keptForNotes.map(\.change.path)))
    }

    private func readNotedLines(_ found: [FileDiff], at tip: String) async -> [String: [String]] {
        var lines: [String: [String]] = [:]
        for path in Set(delegate?.notebook.notes(at: notesPlace).map(\.note.path) ?? []).sorted() {
            guard !Task.isCancelled else { break }
            let diff = found.first { $0.change.path == path }
            if diff?.change.kind == .deleted {
                lines[path] = []
            } else if diff?.unreadable == nil {
                lines[path] = await readLines(path, at: tip, isText: true)
            }
        }
        return lines
    }

    private func showUnrelated(_ branch: ReviewedBranch) {
        clear()
        branchSpan = nil
        loadError =
            "\(branch.shownName) and \(folderBranch ?? "HEAD") have no commits in common: there is nothing to compare."
        isLoading = false
        readOpenFiles()
    }

    /// Shows what a load read; `facts` is `nil` for a copy of several repositories, whose projects keep theirs.
    private func apply(_ found: [FileDiff], lines: [String: [String]], facts: CopyFacts?, keptForNotes: Set<String>) {
        diffs = Dictionary(found.map { ($0.change.path, $0) }, uniquingKeysWith: { first, _ in first })
        fileLines = lines
        let places = places
        allFiles = ReviewTree.ordered(
            found.map { diff in
                var file = ReviewFile(diff)
                file.isKeptForNotes = keptForNotes.contains(file.path)
                file.projectPrefix = CopyProject.project(of: file.path, in: places)?.prefix ?? ""
                return file
            },
            projects: allTreeProjects
        )
        self.facts = facts
        loadError = nil
        isLoading = false
        readOpenFiles()
    }

    /// Reads the agent files the copy changed since it last agreed with its base, each diffed against
    /// that agreed version, the conflicts still open and the files a side could not read; `nil` when they
    /// are not synced, a section without files when they could not be compared.
    func readAgentFiles() async -> AgentFilesRead? {
        guard let project = delegate?.project else { return nil }
        let summary: AgentFilesSummary
        switch await project.reviewAgentFiles.agentFilesSummary(of: copy) {
        case .notSynced:
            return nil
        case .failed(let reason):
            let section = ReviewAgentFiles(
                failure: reason,
                baseName: project.reviewAgentFiles.agentFilesBaseName(of: copy) ?? ""
            )
            return AgentFilesRead(section: section, diffs: [:])
        case .read(let read):
            summary = read
        }
        let unreadable = AgentFilePaths.outermost(summary.unreadable.map(\.path))
        let conflicts = Dictionary(summary.conflicts.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let paths = Set(summary.copyChanges.map(\.path)).union(conflicts.keys)
            .filter { path in !unreadable.contains { PathKey.isWithin(path, $0) } }
            .sorted()
        var files: [ReviewFile] = []
        var diffs: [String: (diff: FileDiff, lines: [String]?)] = [:]
        for path in paths {
            // A newer read replaced this one.
            guard !Task.isCancelled else { return nil }
            guard let versions = await project.reviewAgentFiles.agentFileVersions(of: path, in: copy) else {
                continue
            }
            let made = AgentFileDiff.make(
                path: path,
                agreed: versions.snapshot,
                current: versions.copy,
                contextLines: ReviewStore.contextLines
            )
            var file = ReviewFile(made.diff)
            if conflicts[path] != nil { file.kind = .conflicted }
            files.append(file)
            diffs[path] = made
        }
        // No diff: what the side holds is unknown, and a folder's files are not even listed.
        files += unreadable.map { ReviewFile(path: $0, kind: .modified, additions: 0, deletions: 0) }
        let section = ReviewAgentFiles(
            files: ReviewTree.ordered(files),
            conflicts: conflicts,
            unreadable: unreadable,
            baseName: project.reviewAgentFiles.agentFilesBaseName(of: copy) ?? ""
        )
        return AgentFilesRead(section: section, diffs: diffs)
    }

    /// Shows what a read of the agent files found; `nil` empties the section.
    private func take(_ read: AgentFilesRead?) {
        let section = read?.section ?? ReviewAgentFiles()
        if agentFiles != section { agentFiles = section }
        agentDiffs = read?.diffs ?? [:]
    }

    private func untrackedDiff(_ path: String) async -> NewFileDiff {
        let file = copy.path.appending(path: path)
        let data: Data?
        do {
            // Sized first: a large file is listed without its lines and need not be read at all.
            if let size = try await delegate?.services?.fileSize(file), size > ReviewStore.largestUntrackedFile {
                return NewFileDiff(path: path, unreadable: .tooLarge(bytes: size))
            }
            data = try await delegate?.services?.readFile(file)
        } catch {
            ReviewStore.log.error("Reading a new file failed", error: error)
            data = nil
        }
        // Gone or unreadable since git listed it: no lines, and no reason to give.
        return data.map { NewFileDiff(path: path, data: $0) } ?? NewFileDiff(path: path)
    }
}
