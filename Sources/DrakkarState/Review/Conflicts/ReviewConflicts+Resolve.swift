import DrakkarModel
import DrakkarServices
import Foundation

/// Resolve myself: the target merged or rebased into the workspace in its own folder, the target left as
/// it is, and the Conflicts dialog over the files that stopped it.
extension ReviewConflicts {
    /// Starts resolving the conflicts "Can't merge cleanly" shows in the workspace and opens Conflicts.
    ///
    /// A merge or rebase already stopped there, by its agent or an earlier Resolve myself, opens as it is.
    /// Otherwise uncommitted changes of the workspace, which Abort could not put back, ask for Commit… first
    /// and a working agent asks whether to go on (``ConflictFacts/resolveFirst``); then git merges the
    /// target in without committing, or rebases onto it when Rebase was chosen. Synced files alone in
    /// conflict start no git at all. Nothing happens while only the target's uncommitted changes are in the
    /// way.
    ///
    /// - Parameter anyway: Goes on although an agent works or waits in the workspace: the user said so.
    package func resolveMyself(anyway: Bool = false) async {
        guard case .conflict(var facts) = dialog, !facts.withUncommittedChanges, let project, !isRunning else {
            return
        }
        // A project of a workspace of several repositories resolves in the review of its own repository.
        if let review = delegate?.memberReview(of: facts) {
            closeDialog()
            review.show(.conflict(facts))
            await review.conflicts.resolveMyself(anyway: anyway)
            return
        }
        let workspace = facts.workspace
        let generation = dialogGeneration
        let into = project.mergeTarget(of: workspace)
        // The target may have switched branches or gone, or the workspace, since the dialog opened.
        guard into.branch == facts.target, isCurrent(workspace) else {
            closeDialog()
            notice = .failure(
                title: "Nothing started",
                detail: "\(facts.target) or \(workspace.name) changed since the dialog opened. Merge again."
            )
            return
        }
        let key = PathKey.normalized(workspace.path)
        guard project.finishClaims.finishingByUser.insert(key).inserted else {
            notice = ReviewFinish.busyNotice(workspace, "not merged")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishClaims.finishingByUser.remove(key)
        }
        let stage: ConflictsStage
        switch await resolveStep(for: facts, in: workspace, anyway: anyway, generation: generation) {
        case .open(let next):
            stage = next
        case .ask(let first):
            facts.resolveFirst = first
            dialog = .conflict(facts)
            return
        case .stop:
            return
        }
        guard isCurrent(workspace) else { return }
        workspace.update(operation: stage.operation)
        var seed =
            conflictSessions[key]
            ?? ConflictsFacts(
                workspace: workspace,
                branch: facts.branch,
                into: into,
                way: facts.way,
                stage: stage,
                files: [],
                deleteAfter: facts.deleteAfter
            )
        seed.into = into
        seed.way = facts.way
        seed.deleteAfter = facts.deleteAfter
        seed.message = facts.message
        seed.squashMessage = facts.squashMessage
        await openConflicts(stage, from: seed, replacing: generation)
    }

    /// What Resolve myself goes on with.
    private enum ResolveStep {
        /// Conflicts at this stage.
        case open(ConflictsStage)
        /// The question first.
        case ask(ResolveFirst)
        /// Nothing: the dialog went meanwhile, or a notice says why.
        case stop
    }

    /// Finds the stop already in the workspace, or asks first, or starts git there.
    private func resolveStep(for facts: ConflictFacts, in workspace: WorkspaceModel, anyway: Bool, generation: Int)
        async -> ResolveStep
    {
        guard let project else { return .stop }
        let git = project.services.git
        do {
            if let stopped = try await git.operationInProgress(in: workspace.path) {
                return .open(Self.stage(of: stopped))
            }
            if facts.files.allSatisfy(\.isAgentFile) { return .open(.syncedOnly) }
            let first = try await resolveFirst(in: workspace, anyway: anyway)
            // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
            guard dialogGeneration == generation, isCurrent(workspace) else { return .stop }
            if let first { return .ask(first) }
            return .open(try await start(facts, in: workspace))
        } catch let error as GitError where error == .mergeInProgress || error == .rebaseInProgress {
            // One started meanwhile, by its agent: Conflicts opens on it.
            let stopped: GitOperation?
            do {
                stopped = try await git.operationInProgress(in: workspace.path)
            } catch {
                notice = .failure(title: "Nothing started", detail: ErrorText.of(error))
                return .stop
            }
            guard let stopped else {
                let kind = error == .mergeInProgress ? "merge" : "rebase"
                notice = .failure(
                    title: "Nothing started",
                    detail: "A \(kind) started in \(workspace.name) meanwhile and was finished or aborted outside "
                        + "Review. Try again."
                )
                return .stop
            }
            return .open(Self.stage(of: stopped))
        } catch {
            notice = .failure(title: "Nothing started", detail: ErrorText.of(error))
            return .stop
        }
    }

    /// Takes back the question Resolve myself asked: "Can't merge cleanly" shows again.
    package func cancelResolveFirst() {
        guard case .conflict(var facts) = dialog, facts.resolveFirst != nil else { return }
        facts.resolveFirst = nil
        dialog = .conflict(facts)
    }

    /// Opens Conflicts again for the merge or rebase that waits in `workspace`: Resolve… of the bar.
    ///
    /// What was resolved before Close stays resolved while git waits at the same stop; a rebase that
    /// finished, or synced files alone, open as they were left.
    package func openConflicts(of workspace: WorkspaceModel) async {
        guard delegate?.canMerge(workspace) == true, let project, !isRunning else { return }
        let key = PathKey.normalized(workspace.path)
        let generation = dialogGeneration
        guard project.finishClaims.finishingByUser.insert(key).inserted else {
            notice = ReviewFinish.busyNotice(workspace, "not merged")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishClaims.finishingByUser.remove(key)
        }
        let session = conflictSessions[key]
        let stopped: GitOperation?
        do {
            stopped = try await project.services.git.operationInProgress(in: workspace.path)
        } catch {
            notice = .failure(title: "Conflicts not read", detail: ErrorText.of(error))
            return
        }
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return }
        workspace.update(operation: stopped)
        let left = session.flatMap { $0.stage.operation == nil ? $0.stage : nil }
        guard let stage = stopped.map(Self.stage(of:)) ?? left else {
            conflictSessions[key] = nil
            notice = .failure(title: "Nothing to resolve", detail: "No merge or rebase waits in \(workspace.name).")
            return
        }
        let into = project.mergeTarget(of: workspace)
        var seed =
            session
            ?? ConflictsFacts(
                workspace: workspace,
                branch: workspace.workingBranch ?? workspace.name,
                into: into,
                way: stopped?.isRebase == true ? .rebase : .mergeCommit,
                stage: stage,
                files: [],
                deleteAfter: false
            )
        seed.into = into
        await openConflicts(stage, from: seed, replacing: generation)
    }

    /// The Conflicts dialog `workspace` was left with, shown or not: what its bar says while no git stop is
    /// left (a finished rebase, synced files alone); `nil` without one.
    package func conflictsSession(of workspace: WorkspaceModel) -> ConflictsFacts? {
        conflictSessions[ReviewStore.key(workspace)]
    }

    // MARK: - Reading

    /// Reads what `stage` waits on and shows Conflicts in place of the dialog shown as `generation`; when
    /// that dialog was closed meanwhile, Conflicts is only kept for Resolve….
    private func openConflicts(_ stage: ConflictsStage, from seed: ConflictsFacts, replacing generation: Int) async {
        let facts: ConflictsFacts
        do {
            facts = try await conflictsFacts(stage, from: seed)
        } catch {
            notice = .failure(title: "Conflicts not read", detail: ErrorText.of(error))
            return
        }
        guard isCurrent(facts.workspace) else { return }
        conflictSessions[ReviewStore.key(facts.workspace)] = facts
        guard dialogGeneration == generation else { return }
        show(.conflicts(facts))
    }

    /// Conflicts at `stage`, from what `seed` resolved: at the same stop its list stays, with the files git no
    /// longer stops on resolved; a choice for a synced file stands while its sides are as the choice read them.
    func conflictsFacts(_ stage: ConflictsStage, from seed: ConflictsFacts) async throws -> ConflictsFacts {
        var facts = seed
        facts.stage = stage
        let gitPaths = Set(seed.files.map(\.path))
        let sameStop = seed.stage.operation.map { old in stage.operation?.isSameStop(as: old) == true } ?? false
        if let operation = stage.operation {
            let current = try await gitEntries(of: operation, in: seed)
            let unmerged = Set(current.map(\.path))
            if sameStop {
                facts.files = seed.files + current.filter { !gitPaths.contains($0.path) }
            } else {
                facts.files = current
                for path in gitPaths { facts.resolved[path] = nil }
            }
            for file in facts.files {
                if unmerged.contains(file.path) {
                    facts.resolved[file.path] = nil
                } else if facts.resolved[file.path] == nil {
                    facts.resolved[file.path] = .outside
                }
            }
        } else {
            facts.files = []
            for path in gitPaths { facts.resolved[path] = nil }
        }
        await readSynced(into: &facts)
        if let editor = facts.editor, facts.resolved[editor.path] != nil || (!sameStop && !editor.isSynced) {
            facts.editor = nil
        }
        return facts
    }

    /// The files `operation` stopped on, with what each side did, the kind of a conflict no edit of the file
    /// resolves and the line under the buttons.
    private func gitEntries(of operation: GitOperation, in facts: ConflictsFacts) async throws -> [ConflictEntry] {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let folder = facts.workspace.path
        var entries: [ConflictEntry] = []
        // Both paths of a file against a link read as one conflict.
        var read: [String: ConflictDetails] = [:]
        for file in try await git.unmergedFiles(of: operation, in: folder) {
            var entry = ConflictEntry(path: file.path, branch: file.branch, incoming: file.incoming)
            if let kind = operation.conflictKinds[file.path] {
                entry.kind = kind
                entry.opensMerge = kind == .unmarkedText
                var details = read[file.path]
                if details == nil { details = try await git.conflictDetails(file.path, of: operation, in: folder) }
                if let details {
                    for path in details.paths { read[path] = details }
                    let whole =
                        kind == .whole ? try await wholeKind(file.path, at: operation, in: folder, git: git) : ""
                    entry.line = OperationText.conflictLine(details, names: facts.names, whole: whole)
                }
            } else {
                var sides: [Data?] = []
                if file.branch != .deleted, file.incoming != .deleted {
                    for side in [ConflictSide.branch, .incoming] {
                        let stage = Revision.stage(side.stage(at: operation))
                        sides.append(try await git.fileContents(file.path, at: stage, in: folder))
                    }
                }
                entry.line = Self.mergeRefusal(file.branch, file.incoming, sides: sides, of: facts)
                entry.opensMerge = entry.line == nil
            }
            entries.append(entry)
        }
        return entries
    }

    /// What a file kept whole is, for the line under the buttons: `Binary`, `Too large for Merge…` or
    /// `Not UTF-8`, by the first side that does not read as text.
    private func wholeKind(_ path: String, at operation: GitOperation, in folder: URL, git: any GitClient)
        async throws -> String
    {
        for side in [ConflictSide.branch, .incoming] {
            let stage = Revision.stage(side.stage(at: operation))
            guard let data = try await git.fileContents(path, at: stage, in: folder) else { continue }
            do {
                _ = try TextFormat.decode(data)
            } catch .binary {
                return "Binary"
            } catch .tooLarge {
                return "Too large for Merge…"
            } catch {
                return "Not UTF-8"
            }
        }
        return "Binary"
    }

    /// Reads the synced files that conflict again, with their versions; a choice whose copy or base changed
    /// since goes, and its file is open again.
    private func readSynced(into facts: inout ConflictsFacts) async {
        guard let project, facts.workspace.syncsAgentFiles else {
            facts.synced = []
            facts.syncedVersions = [:]
            for path in facts.syncedChoices.keys { facts.resolved[path] = nil }
            facts.syncedChoices = [:]
            return
        }
        let workspace = facts.workspace
        var entries: [ConflictEntry] = []
        var versions: [String: AgentFileVersions] = [:]
        for file in await project.syncedConflicts.agentFileMergeConflicts(of: workspace) {
            guard let read = await project.syncedConflicts.agentFileVersions(of: file.path, in: workspace) else {
                continue
            }
            let branch = Self.change(from: read.snapshot, to: read.copy)
            let incoming = Self.change(from: read.snapshot, to: read.base)
            let sides = branch == .deleted || incoming == .deleted ? [] : [read.copy, read.base]
            let line = Self.mergeRefusal(branch, incoming, sides: sides, of: facts)
            entries.append(
                ConflictEntry(
                    path: file.path,
                    branch: branch,
                    incoming: incoming,
                    isSynced: true,
                    line: line,
                    opensMerge: line == nil
                )
            )
            versions[file.path] = read
        }
        for (path, _) in facts.syncedChoices {
            let before = facts.syncedVersions[path]
            let now = versions[path]
            guard now == nil || before?.copy != now?.copy || before?.base != now?.base else { continue }
            facts.syncedChoices[path] = nil
            facts.resolved[path] = nil
        }
        facts.synced = entries
        facts.syncedVersions = versions
    }

    /// What one side did to a synced file since both sides agreed on `agreed`.
    private static func change(from agreed: Data?, to side: Data?) -> ConflictChange {
        guard side != nil else { return .deleted }
        return agreed == nil ? .added : .modified
    }

    /// Why Merge… does not open a file: a side deleted it, or a side is not text it can edit; `nil` when it
    /// opens.
    ///
    /// - Parameters:
    ///   - branch: What the workspace's branch did.
    ///   - incoming: What the target did.
    ///   - sides: Both sides' contents, the workspace's first; empty when a side deleted the file.
    ///   - facts: The dialog, for the sides' names.
    /// - Returns: The reason, written under the buttons.
    private static func mergeRefusal(
        _ branch: ConflictChange,
        _ incoming: ConflictChange,
        sides: [Data?],
        of facts: ConflictsFacts
    ) -> String? {
        let (left, right) = (facts.workspace.name, facts.into.name)
        switch (branch, incoming) {
        case (.deleted, .deleted): return "Deleted on both sides: accept either one."
        case (.deleted, _): return "Deleted on \(left): Accept \(left) deletes it, Accept \(right) keeps it."
        case (_, .deleted): return "Deleted on \(right): Accept \(right) deletes it, Accept \(left) keeps it."
        default: break
        }
        for side in sides {
            guard let side else { return "Not a file Merge… opens: accept one side." }
            do {
                _ = try TextFormat.decode(side)
            } catch .binary {
                return "Binary file: accept one side."
            } catch .tooLarge {
                return "Too large for Merge…: accept one side."
            } catch {
                return "Not UTF-8 text: accept one side."
            }
        }
        return nil
    }

    // MARK: - Starting

    /// Why Resolve myself asks before it starts in `workspace`, `nil` when it starts at once.
    private func resolveFirst(in workspace: WorkspaceModel, anyway: Bool) async throws -> ResolveFirst? {
        guard let project else { throw CancellationError() }
        let nested = project.nestedWorktrees(in: workspace.path)
        let status = try await project.services.git.status(in: workspace.path).excluding(nested: nested)
        if !status.changes.isEmpty { return .uncommitted(status.changes.map(\.path).sorted()) }
        if !anyway, delegate?.hasWorkingAgent(in: workspace, besides: nil) == true { return .agentBusy }
        return nil
    }

    /// Merges the target into the workspace without committing, or rebases onto it for Rebase.
    ///
    /// - Returns: Where git stopped; ``ConflictsStage/rebased`` for a rebase that replayed every commit, and
    ///   ``ConflictsStage/syncedOnly`` for a merge with nothing to bring: only synced files are left.
    private func start(_ facts: ConflictFacts, in workspace: WorkspaceModel) async throws -> ConflictsStage {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let started =
            facts.way == .rebase
            ? try await git.startRebase(onto: facts.target, in: workspace.path)
            : try await git.startMerge(facts.target, in: workspace.path)
        switch started {
        case .stopped(let operation): return Self.stage(of: operation)
        case .finished: return facts.way == .rebase ? .rebased : .syncedOnly
        }
    }

    static func stage(of operation: GitOperation) -> ConflictsStage {
        operation.isRebase ? .rebase(operation) : .merge(operation)
    }
}
