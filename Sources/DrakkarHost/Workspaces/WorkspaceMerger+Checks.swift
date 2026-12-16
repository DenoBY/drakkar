import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension WorkspaceMerger {
    /// The checks right before git and git itself, for one merge.
    struct Checks: Sendable {
        let merger: WorkspaceMerger
        let read: Read
        let params: MergeParams
        /// The target the asker saw, which a stop names.
        let shownTarget: String
        let agents: Agents
        /// True once the asker stopped the merge.
        let isStopped: @Sendable () -> Bool

        private var git: CLIGitClient { merger.git }
        private var request: MergeRequest { params.request }
        private var facts: MergeDialogFacts { read.facts }
        private var into: MergeTarget { read.facts.into }
        private var name: String { request.told.name }
        /// The pane whose working is the call itself: an agent's; the user's merge counts every agent.
        private var besides: String? { request.byUser ? nil : request.caller }

        /// Reads again right before git what the merge goes by; returns how it stopped when anything refuses it.
        ///
        /// The synced files at `pending` count as resolved: their choices are written once this passes.
        func beforeGit(pending: Set<String>) async -> MergeEnded? {
            for check in checksBeforeGit(pending: pending) {
                // Each check reads git: an asker that stopped meanwhile is taken before the next.
                if isStopped() { return .stopped(WorkspaceMerger.stoppedByAsker) }
                do {
                    if let ended = try await check() { return ended }
                } catch {
                    return stopped(WorkspaceMerger.stop(error))
                }
            }
            return nil
        }

        /// The checks right before git, in their order; each returns how the merge stops, `nil` when it passes.
        private func checksBeforeGit(pending: Set<String>) -> [@Sendable () async throws -> MergeEnded?] {
            [
                { try await targetRefusal().map(stopped) },
                { try await isAsShown().map(stopped) },
                { into.isParent ? try await parentIsClean().map(stopped) : nil },
                { try await addsNoAgentLink().map(stopped) },
                { await agentFilesMergeCleanly(pending: pending) },
                // Last before git: an agent that started working meanwhile would see its branch rewritten.
                { params.way == .rebase ? try await workspaceRebasesSafely().map(stopped) : nil },
                { into.isMainCheckout ? try await mainAgentKeepsItsFiles().map(stopped) : nil },
            ]
        }

        /// Why the target refuses the merge now: a branch checked out elsewhere or nowhere, which the dialog does not
        /// offer and an agent's merge refuses on its own, or a rebase it cannot take.
        private func targetRefusal() async throws -> MergeStop? {
            let refusal =
                into.checkout == .inFolder
                ? nil : try await merger.refusal(into: into, uncommitted: 0, request: request)?.reason
            guard let reason = refusal ?? (params.way == .rebase ? into.rebaseRefusal : nil) else { return nil }
            return MergeStop(reason: reason, closesDialog: true)
        }

        /// The stop `stop`, marked as one of the checks right before git.
        private func stopped(_ stop: MergeStop) -> MergeEnded {
            var stop = stop
            stop.rightBeforeGit = true
            return .stopped(stop)
        }

        /// Reads the workspace and the main checkout again: the agent may have committed, and the main checkout may be
        /// on another branch now, as git merges into whatever the folder has checked out.
        private func isAsShown() async throws -> MergeStop? {
            let workspace = try await git.status(in: request.workspace)
            // A branch checked out nowhere has no folder to switch: the merge itself moves it only from its tip.
            let targetBranch = into.isMainCheckout ? try await git.status(in: into.folder).branch : into.branch
            let tipMoved = facts.tip.map { $0 != workspace.head } ?? false
            guard tipMoved || workspace.branch != facts.branch || targetBranch != into.branch else { return nil }
            let reason = WorkspaceMerger.changedMeanwhile("\(shownTarget) or \(name)", byUser: request.byUser)
            return MergeStop(reason: reason, closesDialog: true)
        }

        /// Reads the parent workspace again: its agent may have written files or switched branches.
        private func parentIsClean() async throws -> MergeStop? {
            let status = try await git.status(in: into.folder)
            let now = try await merger.deleter.destination(of: request.delete, names: request.names)
            guard status.branch == into.branch, now.target == into else {
                let reason = WorkspaceMerger.changedMeanwhile(shownTarget, byUser: request.byUser)
                return MergeStop(reason: reason, closesDialog: true)
            }
            let inventory = try await merger.deleter.inventory.inventory(
                of: request.project,
                inRepositoryFolder: request.layout.inRepositoryFolder,
                drakkarRoot: request.layout.root
            )
            let nested = WorkspaceMerger.nested(in: inventory, of: into.folder)
            let uncommitted = status.excluding(nested: nested).changes.count
            guard let refusal = try await merger.refusal(into: into, uncommitted: uncommitted, request: request) else {
                return nil
            }
            return MergeStop(reason: refusal.reason, refusal: refusal, uncommittedInTarget: uncommitted)
        }

        /// Reads again whether what the merge takes adds a link at an agent root.
        private func addsNoAgentLink() async throws -> MergeStop? {
            let refusal = try await merger.agentLinkRefusal(
                merging: mergedRevision,
                into: into.branch,
                request: request
            )
            return refusal.map { MergeStop(reason: $0.reason, refusal: $0) }
        }

        /// Checks the workspace's synced files before anything is merged.
        ///
        /// Ones both it and the target changed in the same lines stop the merge as code conflicts do, listed with them.
        /// The files at `pending` are left out: a choice for each is written first.
        private func agentFilesMergeCleanly(pending: Set<String>) async -> MergeEnded? {
            let workspace = request.workspace
            let sync = merger.agentFiles
            guard let base = read.destination.agentFilesBase, await sync.record(of: workspace) != nil else {
                return nil
            }
            // A child whose parent is gone takes its new target as its base first: the gone folder has no files.
            if base.replacing != nil { _ = await sync.check(workspace, base: base, mergedTip: request.told.mergedTip) }
            guard case .read(let summary) = await sync.summary(of: workspace) else { return nil }
            let baseChanged = Set(summary.baseChanges.map(\.path))
            var agentFiles: [ConflictFile] = []
            for change in summary.copyChanges where baseChanged.contains(change.path) {
                guard let versions = await sync.versions(of: change.path, copy: workspace),
                    let count = versions.overlaps
                else { continue }
                agentFiles.append(ConflictFile(path: change.path, conflicts: count, isAgentFile: true))
            }
            let listed = Set(agentFiles.map(\.path))
            for conflict in summary.conflicts where conflict.direction == .toBase && !listed.contains(conflict.path) {
                agentFiles.append(ConflictFile(path: conflict.path, conflicts: nil, isAgentFile: true))
            }
            agentFiles.removeAll { pending.contains($0.path) }
            guard !agentFiles.isEmpty else { return nil }
            var code: [ConflictFile] = []
            if let check = try? await git.checkMerge(facts.branch, into: into.revision, in: into.folder),
                !check.isClean
            {
                code = await merger.conflictFiles(
                    check.conflictedPaths,
                    branch: facts.branch,
                    into: into.revision,
                    counted: true,
                    in: into.folder
                )
            }
            var markers = MarkedAgentFiles()
            // With code conflicts too nothing changes: the agent merges the target in first, then asks again.
            if !request.byUser, code.isEmpty {
                markers = await merger.join(agentFiles.map(\.path), into: workspace, base: base)
            }
            return .conflicted(
                files: code + agentFiles,
                withUncommittedChanges: false,
                markers: markers,
                syncedWritten: false
            )
        }

        /// Reads the workspace again right before a rebase, which replays its branch in its own folder.
        ///
        /// Not while its agent works, as undoing a rebase that stopped would reset what the agent wrote meanwhile, and
        /// not over uncommitted changes, which git refuses to rebase over. The dialog stays: a merge commit or a squash
        /// may go.
        private func workspaceRebasesSafely() async throws -> MergeStop? {
            let key = PathKey.normalized(request.workspace)
            if !(await agents.busy([key], besides)).isEmpty {
                return MergeStop(
                    reason: "Its agent is working — a rebase rewrites the branch under it. Try again when it stops."
                )
            }
            let status = try await git.status(in: request.workspace).excluding(nested: read.nested)
            // Untracked files stay where they are: git stops the rebase rather than overwrite one.
            guard status.changes.contains(where: { $0.kind != .untracked }) else { return nil }
            return MergeStop(reason: "Workspace has uncommitted changes — commit them first to rebase.")
        }

        /// Asks git right before a merge into the main checkout whether it would stash that folder's changes under an
        /// agent other than the asker.
        ///
        /// The stashed files would not come back over what it writes meanwhile. A merge that meets none of them leaves
        /// them in place under the agent.
        private func mainAgentKeepsItsFiles() async throws -> MergeStop? {
            guard await mainAgentWorks() else { return nil }
            let stash = try await git.mergeStashReason(mergedRevision, in: into.folder)
            // Re-check after await: the agent may have stopped meanwhile.
            guard let stash, await mainAgentWorks() else { return nil }
            let target = request.byUser ? into.branch : EditScopeFacts.mainToolName
            let refusal = MergeRefusal.targetAgentWorking(name: target, stash: stash)
            return MergeStop(reason: refusal.reason, refusal: refusal)
        }

        /// True while an agent other than the asker works in the main checkout.
        private func mainAgentWorks() async -> Bool {
            !(await agents.busy([PathKey.normalized(request.project)], besides)).isEmpty
        }

        /// Asks git to merge: in the target's folder, or without one when it is checked out nowhere, from the commit it
        /// is on right now.
        ///
        /// The main checkout's uncommitted changes go into the stash only when the merge needs it, and never while an
        /// agent other than the asker works there.
        func runGit() async throws -> MergeOutcome {
            guard into.checkout == .nowhere else {
                // A working agent passed the last check only because the merge meets none of its files: should it
                // write one since, git refuses rather than the stash take it.
                let leftInPlace = into.isParent ? true : await mainAgentWorks()
                return try await git.merge(
                    mergedRevision,
                    named: facts.branch,
                    strategy: strategy,
                    uncommitted: leftInPlace ? .leftInPlace : .stashed,
                    in: into.folder
                )
            }
            guard let tip = try await git.revision(into.revision, in: into.folder) else {
                throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(into.branch) is gone")
            }
            return try await git.mergeWithoutCheckout(
                mergedRevision,
                into: into.branch,
                at: tip,
                strategy: strategy,
                in: into.folder
            )
        }

        /// What git merges: the tip the facts listed the commits of.
        ///
        /// A commit the agent makes meanwhile stays out. A rebase replays the branch where it is checked out, and a
        /// blank merge message is git's own, which names the branch only when it is merged by name.
        private var mergedRevision: String {
            guard let tip = facts.tip else { return facts.branch }
            switch strategy {
            case .rebase, .mergeCommit(message: nil): return facts.branch
            case .mergeCommit, .squash: return tip
            }
        }

        /// The merge's strategy with its message: the asker's, the agent's title in the default subject, or the
        /// default.
        private var strategy: MergeStrategy {
            switch params.way {
            case .mergeCommit:
                var message = params.message ?? facts.message
                if params.message == nil, let title = params.title {
                    message = ChildMergeMessage(branch: facts.branch, target: into.branch, subject: title).text
                }
                return .mergeCommit(message: message.trimming(.whitespacesAndNewlines).isEmpty ? nil : message)
            case .squash:
                let message = params.squashMessage ?? facts.squashMessage
                return .squash(
                    message: message.trimming(.whitespacesAndNewlines).isEmpty ? facts.squashMessage : message
                )
            case .rebase:
                return .rebase(branchWorktree: request.workspace)
            }
        }
    }
}
