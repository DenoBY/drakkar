import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// What a removal knows to move worktrees into the trash instead of erasing them.
struct TrashSession {
    let request: TrashRequest
    let project: URL
    let commonDir: URL
    /// The gitdir of each linked worktree, keyed by its canonical path.
    let gitdirs: [URL: URL]
    /// The listed worktrees, keyed by canonical path.
    let listed: [URL: Worktree]
    /// What the plan does to each branch, deferred to the purge for a trashed worktree.
    let branchChoices: [String: TrashedWorktree.BranchDeletion]
    /// Branches whose worktree went to the trash: their deletion waits for the purge.
    var deferredBranches: Set<String> = []
    var trashed: [TrashedWorktree] = []
    /// The teardowns readied for the purge, keyed by the canonical path of their worktree.
    var teardowns: [URL: TrashedWorktree.Teardown] = [:]
    /// Readied teardowns that ran because their worktree was erased instead of trashed, not reported yet.
    var ranTeardowns: [RemovalStepResult] = []
}

extension DiskWorkspaceMaker {
    /// Reads what moving the plan's worktrees into the trash needs; `nil` erases them as before.
    func trashSession(for steps: [RemovalStep], in project: URL, request: TrashRequest?) async -> TrashSession? {
        guard let request, steps.contains(where: { if case .remove = $0 { true } else { false } }) else {
            return nil
        }
        do {
            let commonDir = WorktreePaths.canonical(try await git.commonDir(in: project))
            var listed: [URL: Worktree] = [:]
            for worktree in try await git.worktrees(in: project) {
                listed[WorktreePaths.canonical(worktree.path)] = worktree
            }
            var choices: [String: TrashedWorktree.BranchDeletion] = [:]
            for case .deleteBranch(let branch, let force) in steps {
                choices[branch] = force ? .force : .merged
            }
            return TrashSession(
                request: request,
                project: project,
                commonDir: commonDir,
                gitdirs: WorktreePaths.gitdirs(commonDir: commonDir),
                listed: listed,
                branchChoices: choices
            )
        } catch {
            // Without the gitdirs nothing can be put back: Delete erases the folder.
            platform.log.error("Trash unavailable, erasing", detail: String(describing: error))
            return nil
        }
    }

    /// Moves one worktree into the trash; false when it has to be erased instead.
    func moveToTrash(_ worktree: URL, session: inout TrashSession) -> Bool {
        let key = WorktreePaths.canonical(worktree)
        guard let gitdir = session.gitdirs[key], FileManager.default.fileExists(atPath: key.path(percentEncoded: false))
        else {
            return false
        }
        let listed = session.listed[key]
        let branch = listed?.isDetached == false ? listed?.branch : nil
        let folder = TrashedWorktree.trashFolder(
            for: key,
            root: session.request.root.map(WorktreePaths.canonical),
            commonDir: session.commonDir
        )
        let record = TrashedWorktree(
            entry: Self.freeEntryName(in: folder),
            originalPath: key.path(percentEncoded: false),
            trashFolder: folder.path(percentEncoded: false),
            projectRoot: session.project.path(percentEncoded: false),
            commonDir: session.commonDir.path(percentEncoded: false),
            gitdirID: gitdir.lastPathComponent,
            branch: branch,
            branchTip: branch.flatMap { session.request.branchTips?[$0] } ?? listed?.head,
            deleteBranch: branch.flatMap { session.branchChoices[$0] },
            mergedInto: session.request.mergedInto,
            branchCheckFolder: session.request.branchCheckFolder?.path(percentEncoded: false),
            deletedAt: Date(),
            batch: session.request.batch,
            sequence: session.trashed.count,
            teardown: session.teardowns[key]
        )
        do {
            try trash.put(record, log: platform.log)
        } catch {
            platform.log.error("Erasing instead of trashing", detail: String(describing: error))
            return false
        }
        if record.teardown != nil {
            teardowns.keep(record)
        }
        session.trashed.append(record)
        session.teardowns[key] = nil
        if let branch {
            session.deferredBranches.insert(branch)
        }
        return true
    }

    private static func freeEntryName(in folder: URL) -> String {
        while true {
            let entry = UUID().uuidString.prefix(8).lowercased()
            let taken = [entry, entry + ".json"].contains { name in
                FileManager.default.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false))
            }
            if !taken {
                return entry
            }
        }
    }

    // MARK: - Undo and purge

    /// Brings trashed worktrees back, each under its entry's lock: an Undo and a purge, of this client or another,
    /// never work on one entry at once.
    package func restore(_ trashed: [TrashedWorktree]) async -> [RestoreFailure] {
        var failures: [RestoreFailure] = []
        // Parents first: a copy that lived inside a workspace goes back into its folder. The fewer
        // components, the further out; `sequence` orders only the worktrees one removal trashed, while a
        // workspace of several repositories trashes its projects' worktrees, inside the root's, by removals
        // of their own.
        let depth = { (record: TrashedWorktree) in record.original.standardizedFileURL.pathComponents.count }
        let ordered = trashed.sorted { first, second in
            depth(first) == depth(second) ? first.sequence > second.sequence : depth(first) < depth(second)
        }
        for record in ordered {
            let path = WorktreePaths.key(record.original)
            // Putting a copy back would create its parent's folder and block the parent's own Undo.
            if failures.contains(where: { path.hasPrefix(WorktreePaths.key($0.record.original)) }) {
                failures.append(RestoreFailure(record: record, reason: "Its workspace stays in the trash."))
                continue
            }
            guard let lock = WorktreeTrash.lock(record) else {
                failures.append(RestoreFailure(record: record, reason: "A purge is erasing it."))
                continue
            }
            do throws(WorktreeTrashError) {
                defer { WorktreeTrash.release(lock) }
                try trash.takeBack(record, log: platform.log)
            } catch {
                failures.append(RestoreFailure(record: record, reason: error.message))
                continue
            }
            teardowns.forget(record)
            do {
                try await git.repairWorktree(at: record.original, in: URL(filePath: record.projectRoot))
            } catch {
                // The folder is back where git's entry points; repair only fixes relative paths.
                platform.log.error("worktree repair failed", detail: Self.reason(error))
            }
            await noteCameBack(record.original)
        }
        return failures
    }

    /// Records in the worktree's marker that it came back from the trash.
    private func noteCameBack(_ path: URL) async {
        do {
            try await changeMarker(of: path, .cameBackFromTrash)
        } catch {
            platform.log.error("Marking a restored worktree failed", detail: String(describing: error))
        }
    }

    package func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge) async -> PurgeResult {
        await purge(trashed, teardown: teardown, .inline)
    }

    /// Erases trashed worktrees for good, their teardowns run where `teardowns` says.
    func purge(_ trashed: [TrashedWorktree], teardown: TeardownAtPurge, _ teardowns: TeardownRuns) async
        -> PurgeResult
    {
        var result = PurgeResult()
        for record in trashed {
            let purged = await purge(record, teardown: teardown, teardowns)
            result.teardowns += [purged.teardown].compactMap(\.self)
            result.failures += [purged.failure].compactMap(\.self)
            if purged.erased { result.erased.append(record) }
        }
        return result
    }

    /// Erases one trashed worktree: its teardown first, then its folder, git's entry, then its branch as the
    /// user chose.
    ///
    /// Works under the entry's lock, on the record as it is on disk then: another purge, Undo or Erase
    /// anyway may have finished it, or failed its teardown, meanwhile.
    ///
    /// - Returns: The teardown's run when one ran, what stayed with why, and whether the folder went.
    private func purge(_ seen: TrashedWorktree, teardown mode: TeardownAtPurge, _ runs: TeardownRuns) async
        -> PurgedEntry
    {
        guard let lock = WorktreeTrash.lock(seen) else {
            return PurgedEntry(failure: PurgeFailure(record: seen, reason: "another purge is working on it"))
        }
        defer { WorktreeTrash.release(lock) }
        // A failure marked since the caller looked waits for the user, not for another try.
        guard let record = WorktreeTrash.reread(seen), seen.failedTeardown != nil || record.failedTeardown == nil
        else { return PurgedEntry() }
        let original = record.original.appending(path: ".git")
        if FileManager.default.fileExists(atPath: original.path(percentEncoded: false)) {
            if Self.dotGitPoints(at: original, to: record.gitdir) {
                // The folder was moved back by hand: it is a worktree again, not trash.
                WorktreeTrash.forget(record, log: platform.log)
                teardowns.forget(record)
                return PurgedEntry()
            }
            // Another worktree lives there now; git's entry and the branch may be its own.
            return PurgedEntry(
                failure: PurgeFailure(record: record, reason: "\(record.originalPath) is a worktree again")
            )
        }
        guard case .run(let limit) = mode, let teardown = record.teardown else {
            let erased = await erase(record)
            return PurgedEntry(
                failure: erased.problem.map { PurgeFailure(record: record, reason: $0) },
                erased: erased.isGone
            )
        }
        // The record lies where the repository can write: only a teardown Delete readied runs.
        guard teardowns.holds(record) else {
            let reason = "its teardown is not one Drakkar readied, so it does not run; it stays in the trash"
            return PurgedEntry(failure: PurgeFailure(record: record, reason: reason))
        }
        return await purge(record, after: teardown, limit: limit, runs)
    }

    /// Runs the readied teardown of a trashed worktree, stopped after `limit`, then erases it when the
    /// teardown passed; marks the record with the run when it failed or was stopped so.
    private func purge(
        _ record: TrashedWorktree,
        after teardown: TrashedWorktree.Teardown,
        limit: Duration,
        _ runs: TeardownRuns
    ) async -> PurgedEntry {
        let ran: (outcome: SetupOutcome, run: WorkspaceCommandRun)
        if let reason = Self.teardownRefusal(record) {
            let outcome = SetupOutcome.couldNotStart(reason: reason)
            ran = (outcome, WorkspaceCommandRun(outcome, command: teardown.command, started: Date(), duration: .zero))
        } else {
            let folder = record.trashedFolder
            let done = await runs.run { await runReadied(teardown, in: folder, limit: limit) }
            ran = (done.outcome, done.run)
        }
        var kept = record
        guard ran.outcome.succeeded else {
            // A teardown stopped by quitting runs again at the next purge; a failed one waits for the user.
            switch ran.outcome {
            case .cancelled:
                break
            default:
                kept.failedTeardown = ran.run
                save(kept, "Marking a failed teardown")
            }
            let reason = "teardown \(ran.run.summary); the folder stays in the trash"
            return PurgedEntry(
                teardown: PurgedTeardown(record: kept, run: ran.run),
                failure: PurgeFailure(record: kept, reason: reason)
            )
        }
        // Done once: an erase that fails now must not run it again in a half-erased folder.
        kept.teardown = nil
        kept.failedTeardown = nil
        save(kept, "Noting a teardown that ran")
        teardowns.forget(record)
        let erased = await erase(kept)
        return PurgedEntry(
            // The run goes with the record it ran for, which names the workspace.
            teardown: PurgedTeardown(record: record, run: ran.run),
            failure: erased.problem.map { PurgeFailure(record: kept, reason: $0) },
            erased: erased.isGone
        )
    }

    /// What the purge of one trashed worktree did.
    private struct PurgedEntry {
        var teardown: PurgedTeardown?
        var failure: PurgeFailure?
        /// True when its folder was erased, even if git's entry or the branch stayed.
        var erased = false
    }

    /// Why a readied teardown cannot run in the trashed folder, `nil` when it can.
    private static func teardownRefusal(_ record: TrashedWorktree) -> String? {
        // A link put in its place would run the teardown in someone else's folder.
        guard WorktreeTrash.holdsFolder(record) else { return "the folder is no longer in the trash" }
        guard WorktreeTrash.isMarked(record) else { return "git's entry no longer marks it as trashed" }
        return nil
    }

    private func save(_ record: TrashedWorktree, _ step: String) {
        do throws(WorktreeTrashError) {
            try WorktreeTrash.save(record)
        } catch {
            platform.log.error("\(step) failed", detail: error.message)
        }
    }

    /// Erases the folder of a trashed worktree, then git's entry and the branch.
    ///
    /// - Returns: Whether the folder went, and why something stayed, `nil` when everything went.
    private func erase(_ record: TrashedWorktree) async -> (isGone: Bool, problem: String?) {
        do throws(WorktreeTrashError) {
            try await WorktreeTrash.erase(record)
        } catch {
            return (false, error.message)
        }
        await languageServerIndexes?.removeIndexes(inside: record.originalPath)
        var problems: [String] = []
        do throws(WorktreeEntryError) {
            try WorktreeEntries().dropEntry(id: record.gitdirID, commonDir: URL(filePath: record.commonDir))
        } catch .entryNotFound {
            // `git worktree prune` got there first.
        } catch {
            problems.append(String(describing: error))
        }
        if let problem = await deleteBranch(of: record) {
            problems.append(problem)
        }
        WorktreeTrash.forget(record, log: platform.log)
        teardowns.forget(record)
        return (true, problems.isEmpty ? nil : problems.joined(separator: "; "))
    }

    /// Deletes the branch of a purged worktree when the user chose so and it has not moved since; for a
    /// branch deleted as merged at a verified tip (a squash, a merge into a parent, a merged child
    /// Drakkar removed), also only while the branch it went into still holds it.
    private func deleteBranch(of record: TrashedWorktree) async -> String? {
        guard let branch = record.branch, let deletion = record.deleteBranch else { return nil }
        let project = URL(filePath: record.projectRoot, directoryHint: .isDirectory)
        do {
            let tip = try await git.refs(in: project).first { $0.kind == .local && $0.name == branch }?.target
            guard let tip else { return nil }
            // New commits since Delete are work the user did not agree to lose.
            guard tip == record.branchTip else {
                return "\(branch) stays: it got new commits"
            }
            // The target may have undone the merge or dropped the squash since: then `-D` would lose
            // the commits.
            if let target = record.mergedInto, try await !git.holds(target, tip, in: project) {
                return "\(branch) stays: \(target) no longer holds it"
            }
            if deletion == .force {
                try await git.deleteBranch(branch, at: tip, in: project)
            } else {
                try await git.deleteBranch(branch, force: false, in: checkFolder(of: record) ?? project)
            }
            return nil
        } catch {
            return "\(branch) stays: \(Self.reason(error))"
        }
    }

    /// The folder `-d` checks the branch of `record` in, while it is still there; `nil` for the main
    /// checkout.
    ///
    /// Only for the branch Drakkar's hook made for an agent's copy (`drakkar/agent-…`, `drakkar/wf_…`):
    /// any other branch is asked against the main checkout, as always.
    private func checkFolder(of record: TrashedWorktree) -> URL? {
        guard record.deleteBranch == .merged, let branch = record.branch, agents.isCopyBranch(branch),
            let folder = record.branchCheckFolder
        else { return nil }
        var info = stat()
        guard stat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return URL(filePath: folder, directoryHint: .isDirectory)
    }

    package func trashedWorktrees(root: URL?, projects: [URL]) async -> [TrashedWorktree] {
        var folders: [URL] = []
        if let root {
            folders.append(root.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory))
        }
        for project in projects {
            if let commonDir = try? await git.commonDir(in: project) {
                folders.append(
                    commonDir.appending(path: TrashedWorktree.commonDirTrashFolder, directoryHint: .isDirectory)
                )
            }
        }
        var seen: Set<String> = []
        var records: [TrashedWorktree] = []
        for folder in folders where seen.insert(WorktreePaths.canonical(folder).path(percentEncoded: false)).inserted {
            records += WorktreeTrash.records(in: folder)
        }
        return records
    }

    /// True when a worktree's `.git` file names `gitdir`.
    private static func dotGitPoints(at dotGit: URL, to gitdir: URL) -> Bool {
        guard let data = FileManager.default.contents(atPath: dotGit.path(percentEncoded: false)) else {
            return false
        }
        let text = data.lossyUTF8.trimming(.whitespacesAndNewlines)
        guard text.hasPrefix("gitdir:") else { return false }
        let path = String(text.dropFirst("gitdir:".count)).trimming(.whitespaces)
        let target =
            path.hasPrefix("/")
            ? URL(filePath: path, directoryHint: .isDirectory)
            : dotGit.deletingLastPathComponent().appending(path: path, directoryHint: .isDirectory)
        return WorktreePaths.canonical(target) == WorktreePaths.canonical(gitdir)
    }
}
