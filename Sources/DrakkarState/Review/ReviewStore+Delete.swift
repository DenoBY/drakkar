import DrakkarCore
import DrakkarServices
import Foundation

/// What Delete read about the worktrees it removes; it is read again before anything goes.
struct RemovalSnapshot {
    /// Every worktree of the repository as git listed it.
    var worktrees: [ClassifiedWorktree]
    /// The worktree the user deletes, as git spells its path.
    var target: URL
    /// The target and every worktree removed with it, deepest first, the target last.
    var members: [RemovedWorktree]
    /// The project's teardown command when the target is a workspace.
    var teardown: String?
    /// True when the target sits at the tip a squash merge, or a merge into its parent workspace, took,
    /// with nothing outside it, while main lacks its commits (`branch -d` would refuse it).
    ///
    /// Its branch may then go with `branch -D` where Settings say "when merged". Only the target is
    /// verified so; a linked member in another repository never is.
    var squashedAtTip = false

    var hasTeardown: Bool { teardown != nil }

    /// The processes agents of this Drakkar left running in the worktrees, which the removal stops first.
    var leftBehind: [(pid: Int32, name: String)] {
        members.flatMap(\.busy).compactMap { reason in
            guard case .leftBehind(let pid, let name) = reason else { return nil }
            return (pid, name)
        }
    }

    var targetMember: RemovedWorktree? {
        members.first { isTarget($0) }
    }

    func isTarget(_ member: RemovedWorktree) -> Bool {
        PathKey.normalized(member.path) == PathKey.normalized(target)
    }

    /// `choice` as this removal applies it: "when merged" becomes `-D` at a verified squashed tip,
    /// since `git branch -d` refuses a squashed branch.
    func effective(_ choice: RemovalChoice) -> RemovalChoice {
        guard forcesVerifiedTip(choice) else { return choice }
        var forced = choice
        forced.deleteBranch = .force
        return forced
    }

    /// True when `choice` deletes the target's branch with `-D` only because its tip was verified merged,
    /// not because the user agreed to lose its commits.
    func forcesVerifiedTip(_ choice: RemovalChoice) -> Bool {
        squashedAtTip && choice.deleteBranch == .ifMerged
    }

    /// Plans the removal with `choice`.
    func plan(_ choice: RemovalChoice) -> Result<WorktreeRemovalPlan, WorktreeRemovalPlanError> {
        let choice = effective(choice)
        var facts: [URL: RemovalFacts] = [:]
        for member in members {
            facts[member.path] = RemovalFacts(
                uncommittedFiles: member.uncommitted.count,
                uncommittedPaths: Set(member.uncommitted),
                uniqueCommits: member.uniqueCommits,
                busy: member.busy,
                mergedIntoBase: member.mergedIntoBase
            )
        }
        do {
            return .success(
                try WorktreeRemovalPlan.make(
                    target: target,
                    worktrees: worktrees,
                    facts: facts,
                    hasTeardown: hasTeardown,
                    choice: choice
                )
            )
        } catch {
            return .failure(error)
        }
    }

    /// Returns what the removal needs before it can run with `choice`.
    func outcome(_ choice: RemovalChoice) -> DeleteOutcome {
        switch plan(choice) {
        case .success(.steps): .ready
        case .success(.needsConfirmation(let summary)): .needsConfirmation(summary)
        case .failure(let error): .blocked(Self.reason(error))
        }
    }

    /// Returns the paths of the worktrees a removal of `target` takes, deepest first, the target last.
    ///
    /// The plan decides which worktrees go with the target; it is asked with stand-in facts until it
    /// stops naming worktrees it has none for.
    static func members(of target: URL, in worktrees: [ClassifiedWorktree]) throws(WorktreeRemovalPlanError) -> [URL] {
        let everything = RemovalChoice(confirmedLosingWork: true, confirmedBusy: true, deleteBranch: .keep)
        var facts: [URL: RemovalFacts] = [:]
        for _ in 0...worktrees.count {
            do throws(WorktreeRemovalPlanError) {
                let plan = try WorktreeRemovalPlan.make(
                    target: target,
                    worktrees: worktrees,
                    facts: facts,
                    hasTeardown: false,
                    choice: everything
                )
                guard case .steps(let steps) = plan else { return [] }
                return steps.compactMap { step in
                    switch step {
                    case .remove(let url, _, _), .dropStaleEntry(let url): url
                    case .teardown, .unlock, .deleteBranch, .keepBranch: nil
                    }
                }
            } catch .missingFacts(let url) {
                facts[url] = RemovalFacts()
            }
        }
        throw .missingFacts(target)
    }

    /// Returns what got riskier since `old` was shown with `choice`, `nil` when nothing did.
    ///
    /// New uncommitted files, new commits that would go, a worktree that is busy now: each is work the
    /// user has not agreed to lose.
    func change(since old: RemovalSnapshot, choice: RemovalChoice) -> String? {
        let before = Dictionary(
            old.members.map { (PathKey.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for member in members {
            let previous = before[PathKey.normalized(member.path)]
            let added = Set(member.uncommitted).subtracting(previous?.uncommitted ?? [])
            if !added.isEmpty {
                return "New uncommitted files in \(member.name): " + added.sorted().joined(separator: ", ")
            }
            let losesCommits = member.branch == nil || (isTarget(member) && effective(choice).deleteBranch == .force)
            if losesCommits, member.uniqueCommits > 0,
                member.head != previous?.head || member.uniqueCommits > previous?.uniqueCommits ?? 0
            {
                return "\(member.name) got new commits."
            }
            let busyBefore = previous?.busy ?? []
            if member.busy.contains(where: { reason in
                reason.needsConfirmation && !busyBefore.contains { Self.sameHolder($0, reason) }
            }) {
                return "\(member.name) is in use now."
            }
        }
        return nil
    }

    /// True when both reasons are the same holder: a process by its pid, since the name read from its
    /// arguments may change between two reads.
    private static func sameHolder(_ one: BusyReason, _ other: BusyReason) -> Bool {
        if case .process(let pid, _) = one, case .process(let otherPID, _) = other { return pid == otherPID }
        return one == other
    }

    static func reason(_ error: WorktreeRemovalPlanError) -> String {
        switch error {
        case .unknownTarget: "git no longer lists the worktree."
        case .mainCheckout: "The main checkout cannot be deleted."
        case .missingFacts: "A worktree inside it could not be read."
        }
    }

    /// Returns why a removal planned with `choice` cannot run where no dialog asks the user: for each
    /// worktree in the way what holds it or the work it would lose, or why it cannot be planned.
    static func refusal(
        of plan: Result<WorktreeRemovalPlan, WorktreeRemovalPlanError>,
        choice: RemovalChoice
    ) -> String {
        switch plan {
        case .success(.steps): somethingToConfirm
        case .success(.needsConfirmation(let summary)):
            refusal(summary, choice: choice) + " Delete it from Review to confirm."
        case .failure(let error): reason(error)
        }
    }

    private static let somethingToConfirm = "Something in it needs confirming."

    /// The worktrees in the way, the target's own work left out: the caller agreed to lose it
    /// (``DeleteFacts/confirmingOwnWork(_:)``).
    private static func refusal(_ summary: RemovalSummary, choice: RemovalChoice) -> String {
        var sentences: [String] = []
        for entry in summary.entries {
            let name = entry.worktree.lastPathComponent
            if !choice.confirmedBusy, let busy = entry.busy.first(where: \.needsConfirmation) {
                sentences.append(inUse(name, by: busy))
                continue
            }
            guard !choice.confirmedLosingWork, !entry.isTarget else { continue }
            var work: [String] = []
            if entry.uncommittedFiles > 0 {
                work.append(ReviewNaming.plural(entry.uncommittedFiles, "uncommitted file", "uncommitted files"))
            }
            if entry.lostCommits > 0 {
                work.append(ReviewNaming.plural(entry.lostCommits, "commit", "commits") + " on no other branch")
            }
            if !work.isEmpty { sentences.append("\(name) has " + work.joined(separator: " and ") + ".") }
        }
        return sentences.isEmpty ? somethingToConfirm : sentences.joined(separator: " ")
    }

    private static func inUse(_ name: String, by reason: BusyReason) -> String {
        switch reason {
        case .process(let pid, let program):
            "\(program.isEmpty ? "A program" : program) (pid \(pid)) runs in \(name)."
        case .drakkarTab: "\(name) is open in a tab."
        case .claudeLock: "An agent is working in \(name)."
        case .foreignLock(let why): "\(name) is locked: \(why.hasSuffix(".") ? String(why.dropLast()) : why)."
        case .setup(_, isFull: true): "Full setup runs in \(name)."
        case .setup(let command, isFull: false):
            command.isEmpty ? "Setup runs in \(name)." : "Setup \(command) runs in \(name)."
        case .leftBehind(let pid, let program): "\(program) (pid \(pid)) runs in \(name)."
        }
    }
}

/// Why Delete could not read what it removes.
enum RemovalReadError: Error {
    case notListed
    case plan(WorktreeRemovalPlanError)
}

/// The repository a removal reads, open in Drakkar or not: another member of a linked workspace may
/// be in a project that is closed.
struct RemovalContext {
    var root: URL
    var services: StoreServices
    /// Where its workspaces live, `nil` to read it.
    var layout: WorktreeLayout?
    var settings: Settings
    /// Its teardown command and approvals.
    var preferences: ProjectPreferences
    /// Normalized paths of its worktrees that have Drakkar tabs.
    var tabPaths: Set<String>
    /// The first line of each setup or full setup running in its workspaces, by normalized path.
    var runningSetups: [String: String] = [:]
    /// Normalized paths of its workspaces whose full setup runs.
    var runningFullSetups: Set<String> = []
    /// The branch work is measured against: commits not in it are lost with a deleted branch.
    var base: String
    /// The tokens this Drakkar's agents carry (``AppStore/agentTokens``): a process outside its tabs that
    /// carries one was left behind by one of them.
    var agentTokens: Set<String> = []

    /// The context of an open project.
    init(project: ProjectStore, base: String) {
        root = project.project.root
        services = project.services
        layout = project.worktreeLayout
        settings = project.app?.settings ?? Settings()
        preferences = project.app?.preferences(for: root) ?? ProjectPreferences(root: root)
        tabPaths = Set(project.tabs.map { PathKey.normalized($0.workspacePath) })
        // A full setup never runs beside the setup: Delete stops it the same way.
        runningSetups = project.runningSetups.merging(project.runningFullSetups) { setup, _ in setup }
        runningFullSetups = Set(project.runningFullSetups.keys).subtracting(project.runningSetups.keys)
        self.base = base
        agentTokens = project.app?.agentTokens ?? []
    }

    /// The context of a project that is not open: nothing is known yet and it has no tabs.
    init(closedProjectAt root: URL, base: String, app: AppStore, services: StoreServices) {
        self.root = root
        self.services = services
        layout = nil
        settings = app.settings
        preferences = app.preferences(for: root)
        tabPaths = []
        self.base = base
        agentTokens = app.agentTokens
    }

    /// Returns the context of the project at `root`: the open one, else one read from disk.
    static func at(_ root: URL, base: String, app: AppStore, services: StoreServices) -> RemovalContext {
        if let project = app.project(at: root) {
            return RemovalContext(project: project, base: base)
        }
        return RemovalContext(closedProjectAt: root, base: base, app: app, services: services)
    }

    /// Reads the worktrees a removal of the worktree at `path` takes from a fresh worktree list of the
    /// repository, open in Drakkar or not.
    func snapshot(of path: URL, mergedTip: String?) async throws -> RemovalSnapshot {
        let context = self
        let services = context.services
        let root = context.root
        let layout: WorktreeLayout
        if let known = context.layout {
            layout = known
        } else {
            layout = try await services.worktrees.layout(for: root, settings: context.settings)
        }
        let inventory = try await services.inventory.inventory(
            of: root,
            legacyFolder: layout.legacyFolder,
            drakkarRoot: layout.root
        )
        let key = PathKey.normalized(path)
        guard let target = inventory.entries.first(where: { PathKey.normalized($0.worktree.path) == key }) else {
            throw RemovalReadError.notListed
        }
        let paths: [URL]
        do {
            paths = try RemovalSnapshot.members(of: target.worktree.path, in: inventory.entries)
        } catch {
            throw RemovalReadError.plan(error)
        }
        let entries = paths.compactMap { path in inventory.entries.first { $0.worktree.path == path } }
        let busy = await markingLeftBehind(await services.occupancy.busyReasons(of: entries))
        var members: [RemovedWorktree] = []
        for entry in entries {
            let isTarget = entry.worktree.path == target.worktree.path
            // The processes of Drakkar's own tabs are not in `busy`; every process left is someone else's.
            var reasons = busy[entry.worktree.path] ?? []
            // Delete closes the target's own tabs first; a tab in a copy inside it is another agent's work.
            if !isTarget, context.tabPaths.contains(PathKey.normalized(entry.worktree.path)) {
                reasons.append(.drakkarTab)
            }
            let entryKey = PathKey.normalized(entry.worktree.path)
            if let command = context.runningSetups[entryKey] {
                reasons.append(.setup(command: command, isFull: context.runningFullSetups.contains(entryKey)))
            }
            members.append(
                try await removedWorktree(
                    entry,
                    busy: reasons,
                    inventory: inventory,
                    mergedTip: isTarget ? mergedTip : nil,
                    context: context
                )
            )
        }
        let isWorkspace = target.kind == .workspace || target.kind == .legacyWorkspace
        return RemovalSnapshot(
            worktrees: inventory.entries,
            target: target.worktree.path,
            members: members,
            teardown: isWorkspace ? await Self.readTeardown(project: root, preferences: context.preferences) : nil
        )
    }

    /// `busy` with each process outside Drakkar's tabs that carries one of ``agentTokens`` marked left
    /// behind: an agent's background command whose shell ended, which Delete stops without asking.
    private func markingLeftBehind(_ busy: [URL: [BusyReason]]) async -> [URL: [BusyReason]] {
        let pids = Set(
            busy.values.joined().compactMap { reason -> Int32? in
                guard case .process(let pid, _) = reason else { return nil }
                return pid
            }
        )
        guard !pids.isEmpty, !agentTokens.isEmpty else { return busy }
        let marked = await services.leftBehind.marked(
            among: pids,
            carrying: ClaudeEnvironment.token,
            oneOf: agentTokens
        )
        return busy.mapValues { reasons in
            reasons.map { reason in
                guard case .process(let pid, let name) = reason, marked.contains(pid) else { return reason }
                return .leftBehind(pid: pid, name: name)
            }
        }
    }

    /// Reads the work and the branch of one worktree of a removal.
    private func removedWorktree(
        _ entry: ClassifiedWorktree,
        busy: [BusyReason],
        inventory: Inventory,
        mergedTip: String?,
        context: RemovalContext
    ) async throws -> RemovedWorktree {
        let git = context.services.git
        let root = context.root
        let base = context.base
        let path = entry.worktree.path
        let key = PathKey.normalized(path)
        var uncommitted: [String] = []
        var head = entry.worktree.head
        if !entry.worktree.isPrunable {
            let nested = inventory.nestedByCopy.first { PathKey.normalized($0.key) == key }?.value ?? []
            let status = try await git.status(in: path).excluding(nested: nested)
            // Links Drakkar made to the files of a folder of several repositories are no one's work.
            uncommitted = status.changes.map(\.path).filter { !RootFileLinks.isLink($0, in: path, root: root) }
            head = status.head ?? head
        }
        let branch = entry.worktree.isDetached ? nil : entry.worktree.branch
        var unique = 0
        var merged = false
        if let branch {
            unique = try await git.uniqueCommits(branch: branch, in: root)
            merged = try await git.commitCount("\(base)..\(branch)", in: root) == 0
        } else if let head {
            // A detached HEAD has no branch to keep its commits; those outside main go with the folder.
            unique = try await git.commitCount("\(base)..\(head)", in: root)
        }
        if let mergedTip, head == mergedTip {
            unique = 0
            merged = true
        }
        return RemovedWorktree(
            path: path,
            kind: entry.kind,
            branch: branch,
            lock: entry.lock,
            isMissing: entry.worktree.isPrunable,
            busy: busy,
            uncommitted: uncommitted,
            uniqueCommits: unique,
            mergedIntoBase: merged,
            head: head
        )
    }

    /// The project's teardown command, read off the main actor: it may come from a file in the repository.
    @concurrent
    private nonisolated static func readTeardown(project: URL, preferences: ProjectPreferences) async -> String? {
        ProjectWorkspaceSettings.read(project: project, preferences: preferences).teardown
    }
}

extension ReviewStore {
    // MARK: - Delete

    /// Opens the Delete dialog for a workspace, an agent's copy or an external worktree.
    ///
    /// It reads the worktrees removed with it, what keeps each busy, the work each holds and what the
    /// removal needs; the dialog's ``DeleteFacts/outcome`` says whether the user must confirm first.
    package func beginDelete(_ workspace: WorkspaceModel) async {
        // A workspace of several repositories goes with all its projects: ``runGroupDelete(_:choice:)``.
        guard !workspace.isMain, let project, project.workspaceGroup(of: workspace) == nil else { return }
        do {
            let facts = try await deleteFacts(of: workspace, mergedTip: workspace.mergedTip)
            // Re-check after await: the workspace may have been deleted meanwhile.
            guard isCurrent(workspace) else { return }
            show(.delete(facts))
        } catch {
            notice = .failure(title: "\(workspace.name) not deleted", detail: Self.removalMessage(error))
        }
    }

    /// Deletes the worktree of the open Delete dialog as the user chose: teardown, the worktrees in it,
    /// its folder, its tabs and, as `choice` says, its branch.
    ///
    /// Everything is read again first. When the worktrees now hold work or are busy beyond what the
    /// dialog showed, nothing is removed and the dialog shows the new state.
    package func runDelete(choice: RemovalChoice) async {
        guard case .delete(let facts) = dialog, !isRunning, project?.workspaceGroup(of: facts.workspace) == nil else {
            return
        }
        let generation = dialogGeneration
        let workspace = facts.workspace
        let key = PathKey.normalized(workspace.path)
        let project = project
        guard project?.finishingByUser.insert(key).inserted ?? true else {
            notice = Self.busyNotice(workspace, "not deleted")
            return
        }
        isRunning = true
        defer {
            isRunning = false
            project?.finishingByUser.remove(key)
        }
        let fresh: DeleteFacts
        do {
            fresh = try await deleteFacts(of: workspace, mergedTip: workspace.mergedTip)
        } catch {
            closeDialog(ifStill: generation)
            notice = .failure(title: "\(workspace.name) not deleted", detail: Self.removalMessage(error))
            return
        }
        // Re-check after await: the dialog may have been closed or the workspace deleted meanwhile.
        guard dialogGeneration == generation, isCurrent(workspace) else { return }
        let change = fresh.snapshot.change(since: facts.snapshot, choice: choice)
        if refuses(fresh, since: facts, choice: choice, change: change) { return }
        switch fresh.snapshot.plan(choice) {
        case .success(.steps(let steps)):
            closeDialog()
            await stopSetups(in: fresh)
            await executeRemoval(steps, of: workspace, snapshot: fresh.snapshot, choice: choice)
        case .success(.needsConfirmation):
            show(.delete(fresh))
            notice = .failure(
                title: "\(workspace.name) not deleted",
                detail: "Confirm the work that would be lost and the worktrees in use first."
            )
        case .failure(let error):
            closeDialog()
            notice = .failure(title: "\(workspace.name) not deleted", detail: RemovalSnapshot.reason(error))
        }
    }

    /// Shows `fresh` again with why Delete does not run, when what it removes got riskier since the
    /// dialog showed `old` (`change`, or new agent-file edits) or `choice` does not agree to lose its
    /// agent-file edits; true when it refused.
    ///
    /// Git does not see agent-file edits, so the plan cannot ask for them: the dialog's tick does.
    func refuses(_ fresh: DeleteFacts, since old: DeleteFacts, choice: RemovalChoice, change: String?) -> Bool {
        let name = fresh.workspace.name
        if let change = change ?? fresh.agentFilesChange(since: old) {
            show(.delete(fresh))
            notice = .failure(title: "\(name) not deleted: it changed", detail: change)
            return true
        }
        guard !fresh.lostAgentFiles.isEmpty, !choice.confirmedLosingWork else { return false }
        show(.delete(fresh))
        notice = .failure(
            title: "\(name) not deleted",
            detail: "Confirm the work that would be lost and the worktrees in use first."
        )
        return true
    }

    /// Stops the setups `facts` found running, in whichever open project runs each, and returns once they
    /// ended: the dialog said so and the user went on with Delete anyway.
    func stopSetups(in facts: DeleteFacts) async {
        let members = facts.snapshot.members + facts.linkedMembers.flatMap(\.snapshot.members)
        let running = members.filter { member in
            member.busy.contains { if case .setup = $0 { true } else { false } }
        }
        for member in running {
            for store in project?.app?.allStores ?? [] {
                await store.stopSetup(at: member.path)
            }
        }
    }

    /// The notice when a Merge or Delete finds the workspace already being merged or removed, by the
    /// user or by Drakkar's removal of a merged child.
    static func busyNotice(_ workspace: WorkspaceModel, _ outcome: String) -> ReviewNotice {
        .failure(
            title: "\(workspace.name) \(outcome)",
            detail: "It is being merged or removed right now. Try again when that is done."
        )
    }

    /// Reads what the Delete dialog shows and the removal needs.
    ///
    /// - Parameters:
    ///   - workspace: The worktree to delete.
    ///   - mergedTip: A tip of the workspace branch known to be in the branch it was merged into, such as
    ///     the one a squash merge took; at that tip the branch loses nothing and goes with `-D`.
    /// - Returns: The dialog's facts with the removal's snapshot.
    /// - Throws: `RemovalReadError` when git does not list the worktree, or git's error.
    func deleteFacts(of workspace: WorkspaceModel, mergedTip: String?) async throws -> DeleteFacts {
        guard let project else { throw CancellationError() }
        // The dialog counts unsent notes, the ones kept from the last launch too.
        await notesReady()
        let facts = try await copyFacts(of: workspace, base: mainBranch)
        var snapshot = try await removalSnapshot(of: workspace, mergedTip: mergedTip)
        guard let removed = snapshot.targetMember else { throw RemovalReadError.notListed }
        // The branch Drakkar's hook made for an agent's copy is no branch of the user's: once merged it goes
        // with the copy (`-d`), whatever the setting for workspace branches says.
        let ownsCopyBranch =
            workspace.copyState != nil && SubagentCopy.isCopyBranch(facts.branch ?? workspace.branch ?? "")
        let settingsChoice = project.app?.settings.defaultBranchChoice ?? .ifMerged
        let choice = RemovalChoice(deleteBranch: ownsCopyBranch ? .ifMerged : settingsChoice)
        // At the squashed tip every change is in main; the members of a link keep `choice` as it is. A
        // branch whose commits main already has (a merge from a terminal) keeps `-d`: git checks it then.
        snapshot.squashedAtTip =
            mergedTip != nil && removed.head == mergedTip && removed.uniqueCommits == 0 && !facts.commits.isEmpty
        let link = project.app?.link(of: workspace)
        var linked: [LinkedRemoval] = []
        if let link {
            linked = try await linkedRemovals(of: link, besides: workspace)
        }
        var lostAgentFiles = await lostAgentFiles(in: snapshot, of: project)
        for member in linked {
            lostAgentFiles += await self.lostAgentFiles(of: member, workspaceName: workspace.name)
        }
        let folder = PathKey.normalized(workspace.path)
        let root = PathKey.normalized(project.project.root) + "/"
        let tab = project.tab(for: workspace)
        return DeleteFacts(
            workspace: workspace,
            branch: facts.branch ?? workspace.branch,
            folder: folder.hasPrefix(root) ? String(folder.dropFirst(root.count)) : folder,
            unsentNotes: notes(of: workspace).count,
            uncommitted: removed.uncommitted,
            unmergedCommits: facts.commits.count,
            target: mainBranch,
            agent: tab.map(\.primaryKind),
            agentBusy: project.tabs(for: workspace).contains(where: \.isBusy),
            isMerged: workspace.isMerged,
            tip: facts.status.head,
            removed: removed,
            children: snapshot.members.filter { !snapshot.isTarget($0) },
            teardown: snapshot.teardown,
            link: link,
            linkedMembers: linked,
            defaultChoice: choice,
            snapshot: snapshot,
            lostAgentFiles: lostAgentFiles
        )
    }

    /// The agent-file edits the removal `snapshot` reads loses, worktree by worktree in removal order:
    /// the workspace's own, an agent's copy's, and those of the copies inside it.
    ///
    /// Merged edits are carried to their base first, as the removal itself does, the copies inside first
    /// so that theirs reach the workspace before it is read: only those left go with the folders. Files
    /// made from another base than the one it merges into now count too: no carry takes them anywhere.
    ///
    /// - Parameters:
    ///   - snapshot: The worktrees one repository's part of the removal takes.
    ///   - store: The open project of that repository, whose models hold the copies.
    ///   - repository: The name of a linked workspace's other repository, such as `frontend`; its rows
    ///     then name their worktree and base with it. `nil` for the workspace's own repository.
    /// - Returns: The edits, one entry per worktree that holds some.
    private func lostAgentFiles(
        in snapshot: RemovalSnapshot,
        of store: ProjectStore,
        repository: String? = nil
    ) async -> [LostAgentFiles] {
        var lost: [LostAgentFiles] = []
        for member in snapshot.members {
            let key = PathKey.normalized(member.path)
            guard let copy = store.copies.first(where: { PathKey.normalized($0.path) == key }),
                let base = store.agentFilesBaseName(of: copy)
            else { continue }
            // Edits made from a base it no longer merges into go nowhere else: they count too.
            await store.syncAgentFiles(of: copy)
            let edits = await store.uncarriedAgentFiles(of: copy)
            guard edits.keepsCopy else { continue }
            // The other repository's own member is named by its folder, the repository; its copies' base by
            // the repository too, as the workspace has the same name in each.
            let isMember = snapshot.isTarget(member)
            lost.append(
                LostAgentFiles(
                    worktree: copy.path,
                    name: member.name,
                    isTarget: repository == nil && isMember,
                    edits: edits,
                    base: repository.map { isMember ? base : "\(base) in \($0)" } ?? base
                )
            )
        }
        return lost
    }

    /// The agent-file edits a linked workspace's `member` in another repository loses: read with its
    /// project's copies when that project is open, else straight from its folders, as nothing carries
    /// them before they go.
    ///
    /// - Parameters:
    ///   - member: The member, with the worktrees its removal takes.
    ///   - workspaceName: The workspace's name, the same in each repository: the base of a closed
    ///     project's copies.
    /// - Returns: The edits, one entry per worktree that holds some.
    private func lostAgentFiles(of member: LinkedRemoval, workspaceName: String) async -> [LostAgentFiles] {
        guard let project else { return [] }
        if let store = project.app?.project(at: member.projectRoot) {
            return await lostAgentFiles(in: member.snapshot, of: store, repository: member.repository)
        }
        var lost: [LostAgentFiles] = []
        for worktree in member.snapshot.members {
            let edits = await ProjectStore.uncarriedAgentFiles(at: worktree.path, in: project.services.agentFiles)
            guard edits.keepsCopy else { continue }
            let isMember = member.snapshot.isTarget(worktree)
            lost.append(
                LostAgentFiles(
                    worktree: worktree.path,
                    name: worktree.name,
                    isTarget: false,
                    edits: edits,
                    base: isMember ? member.base : "\(workspaceName) in \(member.repository)"
                )
            )
        }
        return lost
    }

    /// Reads the worktrees a removal of `workspace` takes from a fresh worktree list.
    private func removalSnapshot(of workspace: WorkspaceModel, mergedTip: String?) async throws -> RemovalSnapshot {
        guard let project else { throw CancellationError() }
        return try await removalSnapshot(
            of: workspace.path,
            in: RemovalContext(project: project, base: mainBranch),
            mergedTip: mergedTip
        )
    }

    /// Reads the worktrees a removal of the worktree at `path` takes from a fresh worktree list of the
    /// repository `context` describes, open in Drakkar or not.
    func removalSnapshot(of path: URL, in context: RemovalContext, mergedTip: String?) async throws -> RemovalSnapshot {
        try await context.snapshot(of: path, mergedTip: mergedTip)
    }

    /// Takes the tabs of every worktree of the removal, runs the steps and tells what happened.
    ///
    /// The folders go to the trash under `batch`, where Undo finds them until the purge; Undo links
    /// the members of `link` again. A branch `choice` deletes with `-D` only because its tip was
    /// verified merged goes at the purge only while its merge target still holds it.
    ///
    /// Every agent of those tabs stays with its last screen, its claude ended
    /// (``ProjectStore/retireTabs(at:mergedInto:batch:)``); the strip names `mergedInto` after a merge. When a folder
    /// stays, its agents are stopped claudes there again.
    ///
    /// - Parameters:
    ///   - steps: The removal plan.
    ///   - workspace: The worktree removed.
    ///   - snapshot: What the removal read.
    ///   - choice: What the user confirmed and what happens to the branch.
    ///   - batch: The trash batch Undo brings back.
    ///   - link: The linked workspace whose members Undo links again.
    ///   - mergedInto: Where the branch was merged before; `nil` for a Delete without a merge.
    ///   - caller: The agent that asked for the removal; the removal then stops when an agent there works.
    /// - Returns: True when the target is gone.
    @discardableResult
    func executeRemoval(
        _ steps: [RemovalStep],
        of workspace: WorkspaceModel,
        snapshot: RemovalSnapshot,
        choice: RemovalChoice,
        batch: UUID = UUID(),
        link: WorkspaceLink? = nil,
        mergedInto: MergeTarget? = nil,
        askedBy caller: String? = nil
    ) async -> Bool {
        guard let project, isCurrent(workspace) else { return false }
        // A merged workspace's agent files go to its base before the folder does; an unmerged one's go with
        // it, like its code.
        await project.syncAgentFiles(of: workspace)
        // What agents left running there would run on in the trash.
        await stopLeftBehind(in: snapshot)
        // Re-check after await: the workspace may have gone meanwhile.
        guard isCurrent(workspace) else { return false }
        // Nor may a setup have started there (an agent's run_workspace_setup); from here to the removal
        // nothing awaits, and the removal marks its folders busy before it starts.
        if snapshot.members.contains(where: { project.runsCommand(at: $0.path) }) {
            notice = .failure(
                title: "\(workspace.name) not deleted",
                detail: "Its setup is running. Try again once it ends."
            )
            return false
        }
        // Read before anything goes: the target is the parent's branch while the parent is listed.
        let verifiedIn = snapshot.forcesVerifiedTip(choice) ? mergeTarget(of: workspace).branch : nil
        let keys = Set(snapshot.members.map { PathKey.normalized($0.path) })
        // An agent's Delete has no dialog that agreed to stop one: read right before the tabs retire and
        // their agents end, as a prompt typed since the checks would start a turn there.
        if caller != nil, Self.hasWorkingAgent(in: project.tabs, at: keys) {
            notice = .failure(
                title: Self.keptTitle(workspace.name, merged: mergedInto != nil),
                detail: "An agent in it is working."
            )
            return false
        }
        // Agents must not keep running in folders that are about to disappear; their last screens stay.
        project.retireTabs(at: keys, mergedInto: mergedInto, batch: batch)
        for copy in project.copies where keys.contains(PathKey.normalized(copy.path)) {
            if target === copy { pick(project.main) }
            forget(copyAt: copy.path)
        }
        let root = project.project.root
        let preferences = project.app?.preferences(for: root) ?? ProjectPreferences(root: root)
        let result = await project.removeWorktrees(
            plan: steps,
            preferences: preferences,
            trash: TrashRequest(root: project.worktreeLayout?.root, batch: batch, mergedInto: verifiedIn)
        )
        project.app?.trash.keep(result.trashed, batch: batch, link: link)
        await project.refreshGit()
        let gone = report(
            result,
            name: workspace.name,
            undo: result.trashed.isEmpty ? nil : DeleteUndo(batch: batch, name: workspace.name)
        )
        // A folder that stayed keeps its agents, stopped.
        project.app?.restoreRetiredTabs(batch: batch, in: snapshot.members.map(\.path))
        return gone
    }

    /// Stops the processes agents of this Drakkar left running in the worktrees `snapshot` removes, and
    /// returns once they ended.
    ///
    /// - Returns: Those that went and those still running, each as `ugrep (pid 812)`.
    @discardableResult
    func stopLeftBehind(in snapshot: RemovalSnapshot) async -> (stopped: [String], running: [String]) {
        let found = snapshot.leftBehind
        guard !found.isEmpty, let app = project?.app else { return ([], []) }
        let running = await app.services.leftBehind.stop(
            Set(found.map(\.pid)),
            carrying: ClaudeEnvironment.token,
            oneOf: app.agentTokens
        )
        if !running.isEmpty {
            Self.log.error("\(running.count, privacy: .public) processes left behind did not stop before Delete")
        }
        let label = { (process: (pid: Int32, name: String)) in "\(process.name) (pid \(process.pid))" }
        return (
            found.filter { !running.contains($0.pid) }.map(label),
            found.filter { running.contains($0.pid) }.map(label)
        )
    }

    /// The title of the notice when a Delete an agent asked for keeps the workspace: after its merge, or
    /// a Delete by itself.
    static func keptTitle(_ name: String, merged: Bool) -> String {
        merged ? "Merged; \(name) kept" : "\(name) not deleted"
    }

    /// True when a claude pane of the tabs in the folders `keys` works or waits.
    private static func hasWorkingAgent(in tabs: [TabModel], at keys: Set<String>) -> Bool {
        tabs.filter { keys.contains(PathKey.normalized($0.workspacePath)) }.flatMap(\.orderedPanes).contains {
            $0.kind == .claude && $0.displayStatus.isBusy
        }
    }

    /// Undo on a Delete notice: moves the folders back from the trash and refreshes the projects.
    ///
    /// The teardown has not run: it waits for the purge. Closed tabs do not reopen, retired agents come back
    /// stopped.
    package func undoDelete(_ undo: DeleteUndo) async {
        guard let app = project?.app else { return }
        guard let failures = await app.undoDelete(undo.batch) else {
            notice = .failure(
                title: "\(undo.name) not restored",
                detail: "Undo lasts 2 minutes; the folder is erased for good."
            )
            return
        }
        guard !failures.isEmpty else { return }
        notice = .failure(
            title: "\(undo.name) not restored",
            detail: failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
        )
    }

    /// Shows a notice for what happened, with Undo when the folders went to the trash; returns false
    /// when the removal stopped.
    ///
    /// A teardown readied for the trash runs at the purge, so a reason it will not run is told in the
    /// future tense; one that ran because a folder was erased instead tells how it ended.
    func report(_ result: RemovalResult, name: String, undo: DeleteUndo?) -> Bool {
        var title: String?
        // After Undo the agent's edit is not where it was: it says where to look.
        var details = result.steps.compactMap(\.setAside).map { "\($0.file) moved to \($0.folder)/." }
        var stopped: String?
        var teardownFailed = false
        var output: TeardownOutput?
        var undo = undo
        undo?.teardownWaits = result.steps.contains { $0.outcome == .teardownAtPurge }
        for done in result.steps {
            switch (done.step, done.outcome) {
            case (.teardown, .teardown(let outcome)) where !outcome.succeeded:
                let told = Self.teardownReport(outcome, name: name, trashed: undo != nil)
                title = title ?? told.title
                teardownFailed = teardownFailed || told.failed
                details.append(told.detail)
                output = told.output ?? output
            case (.deleteBranch(let branch, _), .failed(let reason)):
                title = title ?? "Deleted \(name); a branch stays"
                details.append("\(branch) not deleted: \(reason)")
            case (.keepBranch(let branch, _), .keptBranch(let commits)):
                title = title ?? "Deleted \(name); a branch stays"
                let only =
                    commits > 0 ? ", " + ReviewNaming.plural(commits, "commit is", "commits are") + " only there" : ""
                details.append("\(branch) is not merged into \(mainBranch)\(only).")
            case (let step, .failed(let reason)) where !step.continuesOnFailure:
                stopped = reason
            case (.dropStaleEntry(let url), .failed(let reason)):
                details.append("git's entry for \(url.lastPathComponent) stays: \(reason)")
            default:
                break
            }
        }
        if let stopped {
            notice = .failure(title: "\(name) not deleted", detail: ([stopped] + details).joined(separator: " "))
            return false
        }
        if let title {
            notice = .deleted(
                title: title,
                detail: details.joined(separator: " "),
                teardownFailed: teardownFailed,
                output: output,
                undo: undo
            )
        } else if undo != nil || !details.isEmpty {
            notice = .deleted(
                title: "\(name) deleted",
                detail: details.joined(separator: " "),
                teardownFailed: false,
                output: nil,
                undo: undo
            )
        }
        return true
    }

    /// What the Delete notice says of a teardown that did not succeed: a reason it won't run at the purge
    /// of a `trashed` folder, or how it ended when it ran because the folder was erased; only the latter
    /// is a failure, with a title and its output.
    private static func teardownReport(_ outcome: SetupOutcome, name: String, trashed: Bool) -> TeardownReport {
        if trashed, isRefusal(outcome) {
            return TeardownReport(title: nil, detail: teardownSkipMessage(outcome), failed: false, output: nil)
        }
        return TeardownReport(
            title: "Deleted \(name) · teardown failed",
            detail: teardownMessage(outcome),
            failed: true,
            output: teardownOutput(outcome, workspace: name)
        )
    }

    /// What the Delete notice says of a teardown.
    private struct TeardownReport {
        var title: String?
        var detail: String
        var failed: Bool
        var output: TeardownOutput?
    }

    /// What a teardown that ran printed, for Show full output; `nil` when it did not run or printed nothing.
    private static func teardownOutput(_ outcome: SetupOutcome, workspace: String) -> TeardownOutput? {
        guard case .finished(let result) = outcome else { return nil }
        let printed = ProjectStore.tail(result.stdoutText + result.stderrText)
        return printed.isEmpty ? nil : TeardownOutput(workspace: workspace, text: printed)
    }

    static func teardownMessage(_ outcome: SetupOutcome) -> String {
        let anyway = "the folder and the branch were removed anyway."
        switch outcome {
        case .finished(let result):
            let output = (result.stderrText + "\n" + result.stdoutText)
                .split(separator: "\n")
                .last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return "Teardown exited with code \(result.status); \(anyway)" + (output.map { " \($0)" } ?? "")
        case .cancelled, .timedOut:
            return "Teardown was stopped; \(anyway)"
        case .couldNotStart(let reason):
            return "Teardown did not start (\(reason)); \(anyway)"
        case .keptChanges(let file):
            return "Teardown did not run: \(file) was changed in this workspace; what it cleans up is still there."
        case .needsApproval(_, _, .repository):
            return "Teardown from .drakkar/workspace.json is not approved, so it did not run."
        case .needsApproval(_, _, .agent):
            return "Teardown waits for Allow, so it did not run."
        case .needsApproval(_, _, .projectFile):
            return "Teardown moved from .drakkar/workspace.json waits for Allow, so it did not run."
        case .needsApproval(_, _, .thisMac):
            return "Teardown is not approved, so it did not run."
        }
    }

    /// True when `outcome` is a reason the teardown did not start, rather than how a run of it ended.
    private static func isRefusal(_ outcome: SetupOutcome) -> Bool {
        switch outcome {
        case .keptChanges, .needsApproval, .couldNotStart: true
        case .finished, .cancelled, .timedOut: false
        }
    }

    /// Why a teardown Delete readied for the purge will not run, said at Delete.
    static func teardownSkipMessage(_ outcome: SetupOutcome) -> String {
        switch outcome {
        case .keptChanges(let file):
            "Teardown won’t run: \(file) was changed in this workspace; what it cleans up stays."
        case .needsApproval(_, _, .repository):
            "Teardown from .drakkar/workspace.json is not approved, so it won’t run."
        case .needsApproval(_, _, .agent):
            "Teardown waits for Allow, so it won’t run."
        case .needsApproval(_, _, .projectFile):
            "Teardown moved from .drakkar/workspace.json waits for Allow, so it won’t run."
        case .needsApproval(_, _, .thisMac):
            "Teardown is not approved, so it won’t run."
        case .couldNotStart(let reason):
            "Teardown won’t run: \(reason)."
        case .finished, .cancelled, .timedOut:
            teardownMessage(outcome)
        }
    }

    static func removalMessage(_ error: any Error) -> String {
        switch error {
        case RemovalReadError.notListed:
            "git no longer lists it. Forget it from the sidebar instead."
        case RemovalReadError.plan(let reason):
            RemovalSnapshot.reason(reason)
        default:
            ProjectStore.message(of: error)
        }
    }
}
