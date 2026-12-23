import DrakkarModel
import DrakkarServices
import Foundation

/// The actions of the Conflicts dialog and its Merge… editor: each takes the workspace as Merge does, so
/// neither an agent's `merge_workspace` nor another Merge or Delete runs under it.
extension ReviewConflicts {
    /// Reads what `resolve` does to the selected files at `paths`: each conflict no edit of a file resolves as
    /// it is now, with the choice it takes, and the question to ask first when work no side keeps is lost.
    ///
    /// - Parameters:
    ///   - resolve: The button pressed.
    ///   - paths: The selected files; a choice takes the one conflict among them.
    /// - Returns: What ``resolveConflicts(_:)`` runs; `nil` when nothing is left to resolve or the conflicts
    ///   could not be read, a notice saying why.
    package func conflictsChoice(_ resolve: ConflictsResolve, paths: [String]) async -> ConflictsChoice? {
        guard case .conflicts(let facts) = dialog, let project else { return nil }
        let wanted = facts.open.filter { paths.contains($0.path) }
        let operation = facts.stage.operation
        var choice = ConflictsChoice(
            resolve: resolve,
            operation: operation,
            synced: wanted.filter(\.isSynced).map(\.path),
            texts: [],
            picks: []
        )
        if let operation {
            if case .accept = resolve {
                choice.texts = wanted.filter { !$0.isSynced && $0.kind == nil }.map(\.path)
            }
            do {
                choice.picks = try await picks(of: wanted, resolve, at: operation, in: facts.workspace.path, project)
            } catch {
                notice = .failure(title: "Not resolved", detail: ErrorText.of(error))
                return nil
            }
        }
        guard !choice.synced.isEmpty || !choice.texts.isEmpty || !choice.picks.isEmpty else { return nil }
        if let operation { choice.question = Self.question(of: choice, at: operation, names: facts.names) }
        return choice
    }

    /// Reads each conflict no edit of a file resolves among `entries` as it is now, with the choice `resolve`
    /// takes for it; both paths of a file against a link read as one.
    private func picks(
        of entries: [ConflictEntry],
        _ resolve: ConflictsResolve,
        at operation: GitOperation,
        in folder: URL,
        _ project: any ReviewConflictsProject
    ) async throws -> [ConflictsChoice.Pick] {
        var picks: [ConflictsChoice.Pick] = []
        var covered: Set<String> = []
        for entry in entries where !entry.isSynced && !covered.contains(entry.path) {
            guard let kind = entry.kind,
                let details = try await project.services.git.conflictDetails(entry.path, of: operation, in: folder)
            else { continue }
            covered.formUnion(details.paths)
            let choice: ConflictChoice =
                switch resolve {
                case .accept(let side): kind.choice(accepting: side)
                case .choose(let choice): choice
                }
            picks.append(ConflictsChoice.Pick(details: details, choice: choice))
        }
        return picks
    }

    /// The question `choice` asks before it loses work no side keeps: the one of its conflict when only one
    /// loses any, a list of the files when several do.
    private static func question(
        of choice: ConflictsChoice,
        at operation: GitOperation,
        names: OperationText.SideNames
    ) -> ConflictQuestion? {
        let losing = choice.picks.compactMap { pick -> (pick: ConflictsChoice.Pick, losses: [String])? in
            let losses = pick.details.losses(choosing: pick.choice)
            return losses.isEmpty ? nil : (pick, losses)
        }
        guard let first = losing.first else { return nil }
        guard losing.count > 1, case .accept(let side) = choice.resolve else {
            return OperationText.question(
                choosing: first.pick.choice,
                losing: first.losses,
                in: first.pick.details,
                of: operation,
                names: names
            )
        }
        return OperationText.question(
            accepting: side,
            losing: losing.flatMap(\.losses),
            of: operation,
            names: names
        )
    }

    /// Resolves the files of `choice`, after its question when it asks one: a synced file only gets the
    /// choice, which the final Merge writes right before it merges; a text file git stopped on takes the
    /// accepted side's version; a conflict no edit resolves takes its choice while it and its files are as
    /// `choice` read them, and is left with a notice when they changed meanwhile, as by an agent.
    ///
    /// Both paths of a file against a link are resolved together; a submodule whose folder stayed where it
    /// was is told in a notice.
    package func resolveConflicts(_ choice: ConflictsChoice) async {
        await runConflicts { facts, project, generation in
            var next = facts
            let paths = choice.synced + choice.texts + choice.picks.flatMap(\.details.paths)
            if let editor = next.editor, paths.contains(editor.path) { next.editor = nil }
            if case .accept(let side) = choice.resolve {
                for path in choice.synced where next.resolved[path] == nil {
                    guard let versions = next.syncedVersions[path] else { continue }
                    next.syncedChoices[path] = side == .branch ? versions.copy : versions.base
                    next.resolved[path] = .accepted(side)
                }
            }
            guard let operation = choice.operation, !choice.texts.isEmpty || !choice.picks.isEmpty else {
                present(next, generation: generation)
                return
            }
            await resolveGit(choice, at: operation, into: &next, git: project.services.git)
            await reread(next, generation: generation)
        }
    }

    /// Resolves the text files and the conflicts no edit resolves of `choice` at `operation`, recording how in
    /// `facts`; the first refusal stops it with a notice.
    private func resolveGit(
        _ choice: ConflictsChoice,
        at operation: GitOperation,
        into facts: inout ConflictsFacts,
        git: any GitClient
    ) async {
        let folder = facts.workspace.path
        do {
            if case .accept(let side) = choice.resolve, !choice.texts.isEmpty {
                try await git.accept(side, paths: choice.texts, of: operation, in: folder)
                for path in choice.texts { facts.resolved[path] = .accepted(side) }
            }
            for pick in choice.picks {
                let outcome = try await git.resolve(pick.details, choosing: pick.choice, of: operation, in: folder)
                for path in pick.details.paths { facts.resolved[path] = ConflictResolution(pick.choice) }
                if case .submoduleLeft(let path, let reason) = outcome {
                    let left = OperationText.submoduleLeft(
                        path,
                        reason: reason,
                        choice: pick.choice,
                        names: facts.names
                    )
                    notice = .done(title: left.title, detail: left.detail)
                }
            }
        } catch GitError.changedOnDisk(let path) {
            notice = .failure(title: "Not resolved", detail: OperationText.choiceChangedWhileChoosing(path))
        } catch {
            notice = .failure(title: "Not resolved", detail: ErrorText.of(error))
        }
    }

    /// Opens Merge… on the file at `path`: its common version and both sides' as text.
    package func openMergeEditor(_ path: String) async {
        await runConflicts { facts, project, generation in
            guard let entry = facts.open.first(where: { $0.path == path }), entry.opensMerge else { return }
            let sides: MergeSides
            do {
                sides = try await mergeSides(of: entry, in: facts, git: project.services.git)
            } catch {
                notice = .failure(title: "Merge… not opened", detail: ErrorText.of(error))
                return
            }
            guard let input = MergeFileInput(path: entry.path, isSynced: entry.isSynced, sides: sides) else {
                notice = .failure(title: "Merge… not opened", detail: "\(path) is not text Merge… can open.")
                return
            }
            // Re-check after await: the dialog may have moved on to another stop meanwhile.
            guard dialogGeneration == generation, case .conflicts(var now) = dialog, now.stage == facts.stage,
                now.resolved[path] == nil
            else { return }
            now.editor = input
            present(now, generation: generation)
        }
    }

    /// Closes Merge… without writing anything: Cancel.
    package func closeMergeEditor() {
        guard case .conflicts(var facts) = dialog, facts.editor != nil else { return }
        facts.editor = nil
        present(facts, generation: dialogGeneration)
    }

    /// Resolves the file open in Merge… with `text`: Apply.
    ///
    /// The text is written with the line endings and byte order mark the file has; the question about
    /// changes not taken is the editor's to ask before. A file changed on disk since Merge… opened, as by its
    /// agent, is not written over: Merge… closes with a notice.
    package func applyMerge(_ text: String) async {
        await runConflicts { facts, project, generation in
            guard let editor = facts.editor else { return }
            let contents = editor.contents(of: text)
            var next = facts
            next.editor = nil
            guard !editor.isSynced else {
                next.syncedChoices[editor.path] = contents
                next.resolved[editor.path] = .merged
                present(next, generation: generation)
                return
            }
            guard let operation = facts.stage.operation else { return }
            do {
                try await project.services.git.resolve(
                    editor.path,
                    with: contents,
                    replacing: editor.onDisk,
                    of: operation,
                    in: facts.workspace.path
                )
                next.resolved[editor.path] = .merged
            } catch let error as GitError where error == .changedOnDisk(path: editor.path) {
                // Merge… closes: its result was made over a file that is no longer there.
                notice = .failure(title: "Not resolved", detail: ErrorText.of(error))
            } catch {
                next.editor = editor
                notice = .failure(title: "Not resolved", detail: ErrorText.of(error))
            }
            await reread(next, generation: generation)
        }
    }

    /// Ticks or clears Delete workspace after merge of the Conflicts dialog.
    package func setConflictsDeleteAfter(_ deleteAfter: Bool) {
        guard case .conflicts(var facts) = dialog, facts.deleteAfter != deleteAfter else { return }
        facts.deleteAfter = deleteAfter
        present(facts, generation: dialogGeneration)
    }

    // MARK: - Abort and Skip

    /// What Abort asks before it undoes the stop; `nil` when it asks nothing.
    ///
    /// A merge with no file resolved yet asks nothing; a rebase always asks, as the commits replayed so far
    /// are dropped.
    package func conflictsAbortQuestion() async -> ConflictsQuestion? {
        guard case .conflicts(let facts) = dialog, let operation = facts.stage.operation else { return nil }
        guard operation.isRebase || !facts.resolvedFiles.isEmpty else { return nil }
        return await question(about: operation, in: facts)
    }

    /// Undoes the merge or rebase in the workspace: its branch goes back to where it was.
    ///
    /// The synced files stay as they are on disk.
    package func abortConflicts() async {
        await runConflicts { facts, project, generation in
            guard let operation = facts.stage.operation else { return }
            if let failure = await project.stoppedOperations.abortOperation(operation, in: facts.workspace) {
                notice = .failure(title: "Not aborted", detail: failure)
                await reread(facts, generation: generation)
                return
            }
            facts.workspace.update(operation: nil)
            conflictSessions[ReviewStore.key(facts.workspace)] = nil
            closeDialog(ifStill: generation)
        }
    }

    /// What Abort of the Changes panel's last line asks before it undoes the stop in `workspace`; `nil` when it
    /// asks nothing.
    ///
    /// A stop Conflicts read asks as Abort of Conflicts does; one it never read, as its agent's, asks as Abort
    /// in Commit does.
    package func stoppedAbortQuestion(of workspace: WorkspaceModel) async -> ConflictsQuestion? {
        guard let operation = workspace.stoppedOperation, let project else { return nil }
        if let facts = conflictSessions[ReviewStore.key(workspace)],
            facts.stage.operation?.isSameStop(as: operation) == true
        {
            guard operation.isRebase || !facts.resolvedFiles.isEmpty else { return nil }
            return await question(about: operation, in: facts)
        }
        let changes = await project.stoppedOperations.changesSinceStop(operation, in: workspace)
        return ConflictsQuestion(operation: operation, changes: changes)
    }

    /// Undoes the merge or rebase stopped in `workspace` from the Changes panel's last line: its branch goes
    /// back to where it was, taken as Merge takes it.
    ///
    /// The synced files stay as they are on disk.
    /// - Parameters:
    ///   - workspace: The workspace in Review.
    ///   - operation: The stop the user saw: the one Abort's question named, or the line showed. Git refuses
    ///     once another took its place, as when the agent continued the rebase meanwhile.
    package func abortStopped(_ workspace: WorkspaceModel, operation: GitOperation) async {
        guard let project, !isRunning, isCurrent(workspace) else { return }
        let key = ReviewStore.key(workspace)
        guard project.finishClaims.finishingByUser.insert(key).inserted else {
            notice = ReviewFinish.busyNotice(workspace, "not aborted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishClaims.finishingByUser.remove(key)
        }
        if let failure = await project.stoppedOperations.abortOperation(operation, in: workspace) {
            notice = .failure(title: "Not aborted", detail: failure)
            return
        }
        workspace.update(operation: nil)
        conflictSessions[key] = nil
    }

    /// What Skip commit asks before it leaves the commit out; `nil` when it asks nothing: no file of the
    /// commit is resolved yet, or there is nothing to skip.
    package func conflictsSkipQuestion() async -> ConflictsQuestion? {
        guard case .conflicts(let facts) = dialog, case .rebase(let operation) = facts.stage, operation.canSkip,
            !facts.resolvedFiles.isEmpty
        else { return nil }
        return await question(about: operation, in: facts)
    }

    /// Leaves out the commit the rebase stopped on and replays the next ones: Conflicts goes on with the next
    /// stop, or the rebase finished.
    package func skipConflictsCommit() async {
        await runConflicts { facts, project, generation in
            guard case .rebase(let operation) = facts.stage, operation.canSkip else { return }
            if let failure = await project.stoppedOperations.skipOperation(operation, in: facts.workspace) {
                notice = .failure(title: "Not skipped", detail: failure)
                await reread(facts, generation: generation)
                return
            }
            var next = facts
            next.skipped += 1
            await reread(next, whenNone: .rebased, generation: generation)
        }
    }

    /// The question about `operation` with the files resolved at it as its unmerged ones, which
    /// ``OperationText`` counts as the resolutions lost, and the files changed since it beyond its own.
    private func question(about operation: GitOperation, in facts: ConflictsFacts) async -> ConflictsQuestion? {
        guard let project else { return nil }
        var stop = operation
        stop.unmergedPaths = facts.files.map(\.path)
        let changes = await project.stoppedOperations.changesSinceStop(stop, in: facts.workspace)
        var shown = operation
        shown.unmergedPaths = facts.resolvedFiles
        return ConflictsQuestion(operation: shown, changes: changes)
    }

    // MARK: - Continue and merge

    /// Runs the main button: Continue replays the next commits of the rebase; Commit and merge, Continue and
    /// merge and Merge into main finish git's part, then merge the workspace into its target the way the
    /// Merge dialog chose, with its message and Delete workspace after merge; the synced files' choices are
    /// written once the merge's checks passed, right before git.
    ///
    /// A synced file whose copy or base changed since its choice stops the merge: it is open again and
    /// nothing of the others is written. A rebase with a working agent is refused by the merge, as Merge's is.
    package func finishConflicts() async {
        guard case .conflicts(let shown) = dialog, let action = shown.mainAction, shown.mainActionBlock == nil else {
            return
        }
        await runConflicts { facts, project, generation in
            var next = facts
            if let operation = facts.stage.operation {
                if let failure = await project.stoppedOperations.continueOperation(operation, in: facts.workspace) {
                    notice = .failure(title: "Not continued", detail: failure)
                    await reread(facts, generation: generation)
                    return
                }
                guard action != .continueRebase else {
                    await reread(next, whenNone: .rebased, generation: generation)
                    return
                }
                let after: GitOperation?
                do {
                    after = try await project.services.git.operationInProgress(in: facts.workspace.path)
                } catch {
                    notice = .failure(title: "Nothing merged", detail: ErrorText.of(error))
                    await reread(next, generation: generation)
                    return
                }
                // Re-check after await: the workspace may have been deleted meanwhile.
                guard isCurrent(facts.workspace) else { return }
                facts.workspace.update(operation: after)
                if let after {
                    // The rebase stopped once more: its next conflicts come first.
                    await reread(next, generation: generation, stopped: after)
                    return
                }
                next.stage = operation.isRebase ? .rebased : .syncedOnly
                next = (try? await conflictsFacts(next.stage, from: next)) ?? next
                present(next, generation: generation)
            }
            await mergeResolved(next, generation: generation)
        }
    }

    /// The synced files' choices of Conflicts, which this Mac's host writes into the workspace right before the
    /// merge, once every check passed.
    private func syncedChoices(of facts: ConflictsFacts, generation: Int) -> SyncedChoices {
        let resolutions = facts.synced.compactMap { entry -> AgentFileResolution? in
            guard let choice = facts.syncedChoices[entry.path], let versions = facts.syncedVersions[entry.path] else {
                return nil
            }
            return AgentFileResolution(path: entry.path, contents: choice, copy: versions.copy, base: versions.base)
        }
        let paths = resolutions.map(\.path)
        return SyncedChoices(
            resolutions: resolutions,
            changed: { [weak self] in await self?.syncedChanged($0, facts: facts, generation: generation) },
            written: { [weak self] in self?.syncedWritten(paths, facts: facts, generation: generation) }
        )
    }

    /// Keeps Conflicts without the choices the host wrote: a merge that fails after this finds them written, not still
    /// to write.
    private func syncedWritten(_ paths: [String], facts: ConflictsFacts, generation: Int) {
        let written = Set(paths)
        facts.workspace.agentFileConflicts.removeAll { written.contains($0.path) }
        var facts = facts
        facts.syncedChoices = [:]
        present(facts, generation: generation)
    }

    /// Opens the files whose copy or base changed since their choice again, with a notice: the host wrote none.
    private func syncedChanged(_ changed: [String], facts: ConflictsFacts, generation: Int) async {
        var facts = facts
        for path in changed {
            facts.syncedChoices[path] = nil
            facts.resolved[path] = nil
        }
        facts = (try? await conflictsFacts(facts.stage, from: facts)) ?? facts
        present(facts, generation: generation)
        notice = .failure(
            title: "Nothing merged",
            detail: changed.joined(separator: ", ") + " changed since you chose. Resolve "
                + (changed.count == 1 ? "it" : "them") + " again."
        )
    }

    /// Merges the workspace into its target once Conflicts left nothing to resolve, as Merge does.
    private func mergeResolved(_ facts: ConflictsFacts, generation: Int) async {
        let workspace = facts.workspace
        // A project of a workspace of several repositories goes in with the others: its Merge opens.
        if let holding = delegate?.groupHolding(workspace) {
            conflictSessions[ReviewStore.key(workspace)] = nil
            closeDialog(ifStill: generation)
            holding.review.groupFinish.groupConflicts[ReviewStore.key(holding.group)] = nil
            await holding.review.groupFinish.beginGroupMerge(holding.group)
            return
        }
        var merge: MergeFacts
        do {
            guard let read = try await delegate?.finish.mergeFacts(of: workspace) else {
                notice = .failure(title: "Nothing merged", detail: "\(workspace.name) has no branch checked out.")
                return
            }
            merge = read
        } catch {
            notice = .failure(title: "Nothing merged", detail: ErrorText.of(error))
            return
        }
        // Re-check after await: the workspace may have been deleted, or the dialog closed, meanwhile.
        guard isCurrent(workspace), dialogGeneration == generation else { return }
        if let message = facts.message { merge.message = message }
        if let squashMessage = facts.squashMessage { merge.squashMessage = squashMessage }
        if let refusal = merge.refusal {
            notice = .failure(title: "Nothing merged", detail: refusal.reason)
            return
        }
        let synced = facts.syncedChoices.isEmpty ? nil : syncedChoices(of: facts, generation: generation)
        guard
            let end = await delegate?.finish.merge(
                merge,
                way: facts.way,
                deleteAfter: facts.deleteAfter,
                generation: generation,
                synced: synced
            )
        else { return }
        switch end {
        case .merged, .conflicted: conflictSessions[ReviewStore.key(workspace)] = nil
        case .stopped: break
        }
    }

    // MARK: - Helpers

    /// Runs `body` on the open Conflicts dialog with its workspace taken, as Merge takes it: no other Merge
    /// or Delete, and no agent's `merge_workspace`, runs meanwhile.
    private func runConflicts(
        _ body:
            @MainActor (
                _ facts: ConflictsFacts, _ project: any ReviewConflictsProject, _ generation: Int
            ) async -> Void
    ) async {
        guard case .conflicts(let facts) = dialog, let project, !isRunning else { return }
        let generation = dialogGeneration
        let key = PathKey.normalized(facts.workspace.path)
        guard project.finishClaims.finishingByUser.insert(key).inserted else {
            notice = ReviewFinish.busyNotice(facts.workspace, "not merged")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project.finishClaims.finishingByUser.remove(key)
        }
        await body(facts, project, generation)
    }

    /// Keeps `facts` for Resolve… and shows them while the dialog shown as `generation` is still open.
    func present(_ facts: ConflictsFacts, generation: Int) {
        conflictSessions[ReviewStore.key(facts.workspace)] = facts
        guard dialogGeneration == generation else { return }
        dialog = .conflicts(facts)
    }

    /// Reads the stop in the workspace again and shows Conflicts as it stands now.
    ///
    /// - Parameters:
    ///   - facts: Conflicts as it was, with what was just resolved.
    ///   - whenNone: The stage once no stop is left: the rebase finished; `nil` when that means the stop was
    ///     finished or aborted outside Review.
    ///   - generation: The Conflicts dialog shown.
    ///   - stopped: The stop already read, not read again.
    private func reread(
        _ facts: ConflictsFacts,
        whenNone: ConflictsStage? = nil,
        generation: Int,
        stopped: GitOperation? = nil
    ) async {
        guard let project else { return }
        let workspace = facts.workspace
        do {
            var stopped = stopped
            if stopped == nil { stopped = try await project.services.git.operationInProgress(in: workspace.path) }
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            workspace.update(operation: stopped)
            let left = facts.stage.operation == nil ? facts.stage : whenNone
            guard let stage = stopped.map(Self.stage(of:)) ?? left else {
                conflictSessions[ReviewStore.key(workspace)] = nil
                closeDialog(ifStill: generation)
                notice = .failure(
                    title: "Nothing to resolve",
                    detail: "The \(facts.stage.operation?.kind.noun ?? "merge") in "
                        + "\(workspace.name) was finished or aborted outside Review."
                )
                return
            }
            let next = try await conflictsFacts(stage, from: facts)
            guard isCurrent(workspace) else { return }
            present(next, generation: generation)
        } catch {
            notice = .failure(title: "Conflicts not read", detail: ErrorText.of(error))
        }
    }

    /// The common version and both sides of `entry`, the workspace's first: git's stages, or a synced file's
    /// agreed, copy's and base's versions.
    private func mergeSides(of entry: ConflictEntry, in facts: ConflictsFacts, git: any GitClient) async throws
        -> MergeSides
    {
        if entry.isSynced {
            let versions = facts.syncedVersions[entry.path]
            return MergeSides(base: versions?.snapshot, left: versions?.copy, right: versions?.base)
        }
        guard let operation = facts.stage.operation else { return MergeSides() }
        return try await MergeSides.read(entry.path, at: operation, in: facts.workspace.path, git: git)
    }
}
