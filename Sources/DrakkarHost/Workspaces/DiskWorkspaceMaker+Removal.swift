import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where the teardowns of a removal or a purge run: in the caller's task, or as parts of a job a stop reaches.
struct TeardownRuns: Sendable {
    private let runs: ScriptRuns?
    private let id: UUID

    /// Runs them in the caller's task: cancelling the caller stops the one running.
    static let inline = TeardownRuns(runs: nil, id: UUID())

    /// Runs them as parts of the job `id` names in `runs`, which `workspace.script.stop` stops.
    static func parts(of id: UUID, in runs: ScriptRuns) -> TeardownRuns {
        TeardownRuns(runs: runs, id: id)
    }

    /// Runs one teardown.
    func run<Value: Sendable>(_ body: @escaping @Sendable () async -> Value) async -> Value {
        guard let runs else { return await body() }
        return await runs.part(of: id, body)
    }
}

/// A `RemovalStep.remove` as the executor runs it.
struct PlannedRemoval {
    let worktree: URL
    let force: WorktreeRemovalForce
    /// The uncommitted files the user agreed to lose.
    let confirmed: Set<String>
}

/// What every step of a removal runs with.
struct RemovalContext {
    /// Root of the main checkout.
    let project: URL
    /// The project's teardown command and approvals.
    let preferences: ProjectPreferences
    /// `$DRAKKAR_PROJECTS` of the teardown, `nil` outside a workspace of several repositories.
    let projects: [String]?
    /// Where its teardowns run.
    let teardowns: TeardownRuns
}

extension DiskWorkspaceMaker: WorkspaceRemover {
    package func remove(
        plan steps: [RemovalStep],
        in project: URL,
        preferences: ProjectPreferences,
        trash request: TrashRequest?,
        projects: [String]?
    ) async -> RemovalResult {
        let context = RemovalContext(project: project, preferences: preferences, projects: projects, teardowns: .inline)
        return await remove(plan: steps, in: context, trash: request)
    }

    /// Runs the steps of a removal, its teardowns where `context` says.
    func remove(plan steps: [RemovalStep], in context: RemovalContext, trash request: TrashRequest?) async
        -> RemovalResult
    {
        var result = RemovalResult()
        var session = await trashSession(for: steps, in: context.project, request: request)
        let tips = request?.branchTips ?? [:]
        for (index, step) in steps.enumerated() {
            let tornDown = result.steps.contains { if case .teardown(.finished) = $0.outcome { true } else { false } }
            let done = await run(step, in: context, tornDown: tornDown, tips: tips, session: &session)
            // A teardown readied for the trash that ran because the folder was erased instead.
            result.steps += session?.ranTeardowns ?? []
            session?.ranTeardowns = []
            result.steps.append(done)
            if done.failed, !step.continuesOnFailure {
                result.skipped = Array(steps[(index + 1)...])
                break
            }
        }
        result.trashed = session?.trashed ?? []
        return result
    }

    /// Runs one step; `tornDown` tells that the teardown already ran in this removal.
    private func run(
        _ step: RemovalStep,
        in context: RemovalContext,
        tornDown: Bool,
        tips: [String: String],
        session: inout TrashSession?
    ) async -> RemovalStepResult {
        let project = context.project
        let outcome: RemovalStepResult.Outcome
        do {
            switch step {
            case .deleteBranch(let branch, _) where session?.deferredBranches.contains(branch) == true:
                // The branch goes with the purge, so Undo finds the worktree's branch where it was.
                outcome = .done
            case .teardown(let worktree):
                return await teardownStep(worktree, in: context, session: &session)
            case .unlock(let worktree):
                try await git.unlockWorktree(at: worktree, in: project)
                outcome = .done
            case .remove(let worktree, let force, let confirmed):
                outcome = try await remove(
                    PlannedRemoval(worktree: worktree, force: force, confirmed: confirmed),
                    in: context,
                    tornDown: tornDown,
                    session: &session
                )
            case .dropStaleEntry(let worktree):
                try await dropEntry(of: worktree, in: project)
                outcome = .done
            case .deleteBranch(let branch, let force):
                outcome = try await deleteBranch(branch, force: force, checkedAt: tips[branch], in: project)
            case .keepBranch(_, let uniqueCommits):
                outcome = .keptBranch(uniqueCommits: uniqueCommits)
            }
        } catch {
            outcome = .failed(reason: Self.reason(error))
        }
        return RemovalStepResult(step: step, outcome: outcome)
    }

    /// Deletes `branch`; with `force`, only while it is still at the tip the removal was checked at.
    private func deleteBranch(
        _ branch: String,
        force: Bool,
        checkedAt tip: String?,
        in project: URL
    ) async throws -> RemovalStepResult.Outcome {
        guard force, let tip else {
            try await git.deleteBranch(branch, force: force, in: project)
            return .done
        }
        let now = try await git.refs(in: project).first { $0.kind == .local && $0.name == branch }?.target
        guard let now else { return .done }
        guard now == tip else { return .failed(reason: "it got new commits") }
        try await git.deleteBranch(branch, at: tip, in: project)
        return .done
    }

    /// Readies the project's teardown for a worktree going to the trash, or runs it now when the worktree
    /// is erased instead.
    ///
    /// Readying does at Delete everything but the run: the approval, the main checkout's `.drakkar/workspace/`
    /// in the worktree (the workspace's own moved aside) and the variables. What stops the teardown then
    /// is reported now, and nothing runs at the purge.
    private func teardownStep(
        _ worktree: URL,
        in context: RemovalContext,
        session: inout TrashSession?
    ) async -> RemovalStepResult {
        let step = RemovalStep.teardown(worktree)
        let request = ScriptRequest(
            script: .teardown,
            workspace: worktree,
            project: context.project,
            preferences: context.preferences,
            variables: .marker(projects: context.projects)
        )
        guard let name = session.map({ $0.request.workspaceName ?? worktree.lastPathComponent }) else {
            guard let ran = await context.teardowns.run({ await run(request) { _ in } }) else {
                return RemovalStepResult(step: step, outcome: .done)
            }
            return RemovalStepResult(step: step, outcome: .teardown(ran.outcome), setAside: ran.setAside, run: ran.run)
        }
        switch await readyTeardown(request, workspaceName: name) {
        case .none:
            return RemovalStepResult(step: step, outcome: .done)
        case .refused(let ran):
            return RemovalStepResult(step: step, outcome: .teardown(ran.outcome), setAside: ran.setAside, run: ran.run)
        case .readied(let teardown, let setAside):
            session?.teardowns[WorktreePaths.canonical(worktree)] = teardown
            return RemovalStepResult(step: step, outcome: .teardownAtPurge, setAside: setAside)
        }
    }

    /// Moves a worktree into the trash, or removes it with git when it cannot go there.
    ///
    /// Re-checked right before, after the plan: an agent or a teardown may have changed files since the
    /// user confirmed, and only the `confirmed` ones may go. A folder erased instead of trashed runs the
    /// teardown readied for it first and is checked again after it. The `.drakkar/workspace/` Drakkar copied for
    /// the teardown is its own change; the `.drakkar.kept/` it moved aside, which git does not see, goes
    /// to the trash, so it stops only an erase for good.
    private func remove(
        _ step: PlannedRemoval,
        in context: RemovalContext,
        tornDown: Bool,
        session: inout TrashSession?
    ) async throws -> RemovalStepResult.Outcome {
        let worktree = step.worktree
        var unconfirmed = try await unconfirmedChanges(of: step)
        let refusal = { (path: String, tornDown: Bool) in
            let ran = tornDown ? "; teardown already ran" : ""
            return RemovalStepResult.Outcome.failed(
                reason: "\(path) in \(worktree.lastPathComponent) changed after the check, so it stays\(ran)"
            )
        }
        if let first = unconfirmed.first(where: { !DrakkarFolder.isSetAside($0) }) {
            return refusal(first, tornDown)
        }
        // A rename that fails, such as across volumes, erases the folder: no Undo.
        if var current = session, moveToTrash(worktree, session: &current) {
            session = current
            return .done
        }
        if let first = unconfirmed.first ?? Self.setAsideFolder(in: worktree) {
            return refusal(first, tornDown)
        }
        if let teardown = session?.teardowns.removeValue(forKey: WorktreePaths.canonical(worktree)) {
            let ran = await context.teardowns.run { await runReadied(teardown, in: worktree, limit: nil) }
            session?.ranTeardowns.append(
                RemovalStepResult(step: .teardown(worktree), outcome: .teardown(ran.outcome), run: ran.run)
            )
            // Re-check after await: the teardown, or an agent meanwhile, may have left files.
            unconfirmed = try await unconfirmedChanges(of: step)
            if let first = unconfirmed.first ?? Self.setAsideFolder(in: worktree) {
                return refusal(first, true)
            }
        }
        try await git.removeWorktree(at: worktree, force: step.force, in: context.project)
        await languageServerIndexes?.removeIndexes(inside: worktree.path(percentEncoded: false))
        return .done
    }

    /// The changed and untracked files of the worktree the user did not confirm, leaving out the
    /// `.drakkar/workspace/` Drakkar copied there.
    private func unconfirmedChanges(of step: PlannedRemoval) async throws -> [String] {
        let worktree = step.worktree
        var unconfirmed = try await git.status(in: worktree).changes.map(\.path).filter { !step.confirmed.contains($0) }
        if unconfirmed.contains(where: DrakkarFolder.contains), try await holdsCopiedDrakkarFolder(worktree) {
            unconfirmed.removeAll(where: DrakkarFolder.contains)
        }
        return unconfirmed
    }

    /// Drops the gitdir entry whose `gitdir` file names `worktree`.
    private func dropEntry(of worktree: URL, in project: URL) async throws {
        let commonDir = try await git.commonDir(in: project)
        let entries = commonDir.appending(path: "worktrees", directoryHint: .isDirectory)
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: entries.path(percentEncoded: false))) ?? []
        let target = PathKey.normalized(worktree)
        let id = ids.first { id in
            let gitdir = entries.appending(path: id, directoryHint: .isDirectory)
            return WorktreeEntries.worktreeDotGit(gitdir: gitdir).map {
                PathKey.normalized($0.deletingLastPathComponent())
            }
                == target
        }
        guard let id else {
            throw WorktreeEntryError.entryNotFound(id: worktree.lastPathComponent)
        }
        try WorktreeEntries().dropEntry(id: id, commonDir: commonDir)
    }

    /// The first folder a teardown moved aside in `worktree`, `nil` when there is none.
    static func setAsideFolder(in worktree: URL) -> String? {
        // A folder that cannot be listed cannot be erased either: git fails on it the same way.
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: worktree.path(percentEncoded: false))) ?? []
        return entries.sorted().first(where: DrakkarFolder.isSetAside)
    }
}
