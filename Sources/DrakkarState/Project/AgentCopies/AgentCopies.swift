import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the agents' copies of a project take from the app: the subagents its agents run, the copies of
/// several repositories they made and the trash Clean up keeps copies in.
@MainActor
protocol AgentCopiesApp: AnyObject {
    var subagentActivity: SubagentActivity { get set }
    func isAlive(_ runner: SubagentRunner) -> Bool
    var subagentRuns: Int { get }
    var liveAgentSessions: Set<String> { get }
    var busyProcessCheckInterval: Duration { get }
    var workspaceGroups: [WorkspaceGroup] { get }
    func groupCopyParts(in folder: URL, of group: WorkspaceGroup) -> [(store: ProjectStore, copy: WorkspaceModel)]
    func holdsTabs(inside folder: URL, of group: WorkspaceGroup) -> Bool
    var removingGroupCopies: Set<String> { get set }
    func preferences(for root: URL) -> ProjectPreferences
    var trash: TrashKeeper { get }
}

extension AppStore: AgentCopiesApp {}

/// What the agents' copies of a project need from the project.
@MainActor
protocol AgentCopiesDelegate: AnyObject {
    /// True for a hidden member of a folder of several repositories.
    var isMember: Bool { get }
    var mainName: String { get }
    var notice: ProjectNotice? { get set }
    var agentFilesCarry: AgentFilesCarryNotice? { get set }
    func workspace(at path: URL) -> WorkspaceModel?
    func countBase(of parentPath: URL) -> String
    func mergeParent(of workspace: WorkspaceModel) -> WorkspaceModel?
    func mergeTarget(of workspace: WorkspaceModel) -> MergeTarget
    func listsTabRows(at path: URL) -> Bool
    func refreshBusy(workRead: Set<ObjectIdentifier>) async
    func refreshBusy(of checked: [WorkspaceModel], workRead: Set<ObjectIdentifier>) async
    func refreshGit() async
    /// Stops the language servers of the copy at `path` and waits for them.
    func stopLanguageServers(in path: URL) async
    /// The context a removal of one of the project's worktrees reads, measured against `base`.
    func removalContext(base: String) -> RemovalContext
    /// Removes the subagent's copy of several repositories that `copy`, this project's copy, is in, when it is clean.
    func removeGroupCopyIfClean(containing copy: WorkspaceModel) async
}

extension ProjectStore: AgentCopiesDelegate {
    func countBase(of parentPath: URL) -> String {
        worktrees.countBase(of: parentPath)
    }

    func refreshBusy(workRead: Set<ObjectIdentifier>) async {
        await worktrees.refreshBusy(workRead: workRead)
    }

    func refreshBusy(of checked: [WorkspaceModel], workRead: Set<ObjectIdentifier>) async {
        await worktrees.refreshBusy(of: checked, workRead: workRead)
    }

    func stopLanguageServers(in path: URL) async {
        await files?.languages.stopLanguageServers(in: path)?.value
    }

    func removalContext(base: String) -> RemovalContext {
        RemovalContext(project: self, base: base)
    }

    func removeGroupCopyIfClean(containing copy: WorkspaceModel) async {
        await app?.removeGroupCopyIfClean(containing: copy, in: self)
    }
}

/// The agents' copies of a project as Drakkar follows them: the checks that remove subagents' copies and carry
/// their agent files, the watch on the processes that keep them busy, the copies waiting for their markers, and
/// what git said about their commits, kept by the commits it was asked about.
@MainActor
@Observable
package final class AgentCopies {
    static let log = DrakkarLog(.workspaces)
    /// The most trial merges ``heldChanges`` keeps; past it, it starts over.
    private static let heldChangesLimit = 256

    /// True while Clean up moves clean agents' copies to the trash, so two never run at once.
    @ObservationIgnored var isCleaning = false
    /// When a listing first found each subagent's copy in the agents folder that still has no marker, by
    /// normalized path (``markerWaitStart(of:isKnown:firstListing:)``).
    @ObservationIgnored var awaitingMarker: [String: ContinuousClock.Instant] = [:]
    /// How long a new subagent's copy stays out of the lists waiting for its marker before it shows without
    /// an owner.
    @ObservationIgnored var markerWait = Duration.seconds(10)
    /// The rows of subagents' copies of this folder's workspaces when the folder has no git, which no
    /// worktree list names, by the copy's normalized folder.
    @ObservationIgnored private var groupCopyRows: [String: GroupCopyRow] = [:]
    /// Subagents' copies to check for removal, by normalized path; one task checks them in turn.
    @ObservationIgnored private var pendingRemovalChecks: Set<String> = []
    @ObservationIgnored private(set) var removalCheckTask: Task<Void, Never>?
    /// Copies whose agent files to check for a merge either way, by normalized path; one task checks them in turn.
    @ObservationIgnored private var pendingAgentFileChecks: Set<String> = []
    @ObservationIgnored private(set) var agentFileCheckTask: Task<Void, Never>?
    /// Copies whose agent-file check a Merge or removal held off, by normalized path: checked once it lets go.
    @ObservationIgnored var heldAgentFileChecks: Set<String> = []
    /// Checks the processes that keep copies busy, while any does, for having exited.
    @ObservationIgnored private(set) var busyProcessWatch: Task<Void, Never>?
    /// Agents' copies the last quit check found Drakkar's own work in, by normalized path
    /// (``checkStoppedByQuit(_:)``).
    @ObservationIgnored var stoppedByQuit: Set<String> = []
    /// What git's trial merges said about branches whose commits a parent lacks, by both commits:
    /// whether the parent has their changes anyway (``hold(of:in:)``).
    @ObservationIgnored private var heldChanges: [HeldChangesKey: Bool] = [:]
    /// How a parent's commit holds a copy's commit, by both commits (``hold(of:in:)``).
    @ObservationIgnored private var parentHolds: [HeldChangesKey: ParentHold] = [:]
    /// The branches and remote branches as last read for the copies' work, and the number that names
    /// that set of refs: it changes whenever a read finds them different.
    @ObservationIgnored private var branchTips: (tips: [String], generation: Int) = ([], 0)
    /// Reads of the refs for the copies' work started so far; each one's number orders the work it reads.
    @ObservationIgnored private var refsReads = 0
    /// Unique commits of branches, by branch, as counted with the refs of ``branchTips`` generation.
    @ObservationIgnored private var uniqueCommitCounts: (generation: Int, counts: [String: Int]) = (0, [:])
    /// The project whose copies these are.
    @ObservationIgnored weak var delegate: (any AgentCopiesDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    /// The watch on the project's folders: where the workspaces live, and the refreshes.
    let watch: ProjectWatch
    /// The merges and removals of the project's workspaces under way, which the copies' checks leave alone.
    let removals: WorkspaceRemovals
    /// The workspaces of the folder of several repositories, whose subagents' copies go as one.
    let groups: WorkspaceGroups
    @ObservationIgnored weak let app: (any AgentCopiesApp)?

    init(
        model: ProjectModel,
        watch: ProjectWatch,
        removals: WorkspaceRemovals,
        groups: WorkspaceGroups,
        app: (any AgentCopiesApp)?
    ) {
        self.model = model
        self.watch = watch
        self.removals = removals
        self.groups = groups
        self.app = app
        removals.holds = self
    }

    /// Cancels the checks and the watch: the project stops watching.
    func stop() {
        removalCheckTask?.cancel()
        agentFileCheckTask?.cancel()
        busyProcessWatch?.cancel()
        removalCheckTask = nil
        agentFileCheckTask = nil
        busyProcessWatch = nil
        pendingRemovalChecks = []
        pendingAgentFileChecks = []
        heldAgentFileChecks = []
    }

    // MARK: - Checks

    /// True while subagents' copies wait for or go through the removal check: a copy kept meanwhile may
    /// still go.
    package var checksRemovals: Bool {
        removalCheckTask != nil || !pendingRemovalChecks.isEmpty
    }

    /// Puts the subagents' copies at `keys`, normalized paths, in line for the removal check.
    func queueRemovalChecks(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        pendingRemovalChecks.formUnion(keys)
        guard removalCheckTask == nil else { return }
        // Holds the copies only while one copy is checked; closing the project cancels it.
        removalCheckTask = Task { [weak self] in
            while !Task.isCancelled, let key = self?.pendingRemovalChecks.popFirst() {
                await self?.checkRemoval(ofCopyAt: key)
            }
            if !Task.isCancelled { self?.removalCheckTask = nil }
        }
    }

    /// Puts the copies at `keys`, normalized paths, in line for the check of their agent files.
    func queueAgentFileChecks(_ keys: [String]) {
        guard !model.isClosed, !keys.isEmpty else { return }
        pendingAgentFileChecks.formUnion(keys)
        guard agentFileCheckTask == nil else { return }
        // Holds the copies only while one workspace is checked; closing the project cancels it.
        agentFileCheckTask = Task { [weak self] in
            while !Task.isCancelled, let key = self?.pendingAgentFileChecks.popFirst() {
                await self?.syncAgentFiles(ofCopyAt: key)
            }
            if !Task.isCancelled { self?.agentFileCheckTask = nil }
        }
    }

    // MARK: - Busy processes

    /// Checks every ``AgentCopiesApp/busyProcessCheckInterval`` whether the processes that keep copies busy
    /// still run, while any does; a copy none of whose processes runs any more is checked again by itself,
    /// and a subagent's copy then goes through the removal check like any other.
    ///
    /// A process exits without telling anyone, such as a test an agent left stopped in its copy and the
    /// user killed: its copy would say `working` until its row opened again.
    func watchBusyProcesses() {
        guard busyProcessWatch == nil, !model.isClosed, !processBusyCopies.isEmpty else { return }
        busyProcessWatch = Task { [weak self] in
            // Pids already found gone: a copy that still names only these is not checked again for them.
            var gone: Set<Int32> = []
            while let interval = self?.app?.busyProcessCheckInterval {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, let delegate else { return }
                let watched = processBusyCopies.filter { !$0.pids.isSubset(of: gone) }
                guard !watched.isEmpty else { break }
                let pids = watched.reduce(into: Set<Int32>()) { $0.formUnion($1.pids) }
                let running = await model.services.occupancy.runningProcesses(among: pids)
                // Re-check after await: the project may have closed.
                guard !Task.isCancelled else { return }
                gone.formUnion(pids.subtracting(running))
                let freed = watched.filter { $0.pids.isDisjoint(with: running) }.map(\.copy)
                guard !freed.isEmpty else { continue }
                await delegate.refreshBusy(of: freed, workRead: [])
                guard !Task.isCancelled else { return }
                scheduleSubagentCopyChecks(of: freed)
            }
            self?.busyProcessWatch = nil
        }
    }

    /// The present agents' copies and external worktrees that processes keep busy, as last checked, with
    /// the pids of those processes.
    private var processBusyCopies: [(copy: WorkspaceModel, pids: Set<Int32>)] {
        model.watchedCopies.compactMap { copy in
            let pids = Set(
                (copy.busyReasons ?? []).compactMap { reason -> Int32? in
                    guard case .process(let pid, _) = reason else { return nil }
                    return pid
                }
            )
            return pids.isEmpty ? nil : (copy, pids)
        }
    }

    /// Checks which agents' copies hold work that quitting Drakkar would stop: a process its tabs run
    /// or a live lock of an agent they run.
    ///
    /// A copy with a Drakkar tab is left out: the quit confirmation names its agents. So is everyone
    /// else's work, which goes on after Drakkar quits.
    func checkCopiesStoppedByQuit() async {
        let checked = model.agentWorktrees.values.flatMap(\.self).filter {
            $0.availability == .present && model.tabs(for: $0).isEmpty
        }
        await checkStoppedByQuit(checked.compactMap { watch.entry(at: $0.path) })
    }

    /// True when quitting Drakkar would stop work in the agent's copy, by the last quit check and the
    /// subagents Drakkar's hooks follow; a copy with a Drakkar tab never, its agents are named instead.
    func isStoppedByQuit(_ copy: WorkspaceModel) -> Bool {
        guard model.tabs(for: copy).isEmpty else { return false }
        if stoppedByQuit.contains(PathKey.normalized(copy.path)) { return true }
        guard let app else { return false }
        let activity = app.subagentActivity
        let runner = subagentMarker(of: copy).flatMap { activity.runner(in: $0, at: copy.path) }
        return (runner ?? activity.workflowRunner(at: copy.path)).map(app.isAlive) ?? false
    }

    /// Checks which of the agents' copies at `entries` hold work that quitting Drakkar would stop: a process
    /// its tabs run or a live lock of an agent they run.
    func checkStoppedByQuit(_ entries: [ClassifiedWorktree]) async {
        guard !entries.isEmpty else {
            stoppedByQuit = []
            return
        }
        let found = await model.services.occupancy.busyReasons(of: entries, own: .stoppedByQuit)
        stoppedByQuit = Set(
            found.filter { $0.value.contains(where: Self.isStoppedByQuit) }.map { PathKey.normalized($0.key) }
        )
    }

    private static func isStoppedByQuit(_ reason: BusyReason) -> Bool {
        switch reason {
        case .process, .leftBehind, .agentLock(_, alive: true): true
        case .agentLock(_, alive: false), .foreignLock, .drakkarTab, .setup, .unchecked: false
        }
    }

    // MARK: - Markers

    /// When a listing first found `entry`, a subagent's copy in the agents folder without its marker yet; `nil`
    /// for any other entry, and for one the project's first listing finds.
    ///
    /// `worktree-create` writes the marker, which names the tab whose agent asked for the copy, right after
    /// `git worktree add`, and git lists the copy from the start of the add. Listed in between, its row would
    /// stand under its parent's own row and jump under its tab once the marker came: ``ProjectWorktrees/adopt(_:)``
    /// leaves it out for up to ``markerWait`` from this moment. One found on opening the project is an earlier
    /// run's copy whose hook failed, and shows at once without an owner.
    ///
    /// - Parameters:
    ///   - entry: A worktree of the new listing.
    ///   - isKnown: True when the copy already has a model: it never leaves the lists again.
    ///   - firstListing: True for the project's first listing.
    /// - Returns: The moment its wait began; `nil` when the entry does not wait.
    func markerWaitStart(of entry: ClassifiedWorktree, isKnown: Bool, firstListing: Bool) -> ContinuousClock.Instant? {
        guard case .agent = entry.kind, entry.marker == nil, !isKnown, isInAgentsFolder(entry.worktree.path) else {
            return nil
        }
        let key = PathKey.normalized(entry.worktree.path)
        if let since = awaitingMarker[key] { return since }
        guard !firstListing else { return nil }
        // The listing after the wait shows the copy, marker or not, though no folder changes by then.
        let wait = markerWait
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.watch.scheduleRefresh(.full)
        }
        return .now
    }

    /// True for a path in `<root>/<repository key>/agents/`, where only `worktree-create` puts copies.
    private func isInAgentsFolder(_ path: URL) -> Bool {
        guard let root = watch.worktreeLayout?.root else { return false }
        guard let inner = PathKey.relative(PathKey.normalized(path), to: PathKey.normalized(root)) else { return false }
        let components = inner.split(separator: "/")
        return components.count > 2 && components[1] == WorktreeLocation.agentsFolder
    }

    // MARK: - Rows of copies of several repositories

    /// The row of the copy at `folder`, made once, named and shown like `copy`, one of its projects' copies.
    func groupCopyRow(
        at folder: URL,
        like copy: WorkspaceModel,
        of group: WorkspaceGroup,
        under workspace: URL
    ) -> WorkspaceModel {
        let key = PathKey.normalized(folder)
        if let row = groupCopyRows[key], row.group == group.id {
            row.model.update(branch: copy.branch)
            return row.model
        }
        let model = WorkspaceModel(
            path: folder,
            isMain: false,
            branch: copy.branch,
            folderName: folder.lastPathComponent,
            kind: copy.kind
        )
        model.markerBranch = copy.markerBranch
        model.update(parentPath: workspace)
        groupCopyRows[key] = GroupCopyRow(model: model, group: group.id, workspace: PathKey.normalized(workspace))
        return model
    }

    /// Drops the rows under the workspace whose normalized folder is `workspace` but those at `shown`.
    func keepGroupCopyRows(under workspace: String, only shown: Set<String>) {
        groupCopyRows = groupCopyRows.filter { $0.value.workspace != workspace || shown.contains($0.key) }
    }

    /// The row that `copy` is, `nil` for any other copy.
    func groupCopyRow(of copy: WorkspaceModel) -> GroupCopyRow? {
        groupCopyRows[PathKey.normalized(copy.path)].flatMap { $0.model === copy ? $0 : nil }
    }

    // MARK: - Refs and commits

    /// Lists the refs once for the copies whose work is read next.
    func readRefs() async -> CopyRefs {
        refsReads += 1
        let number = refsReads
        guard let refs = try? await git.refs(in: model.project.root) else {
            return CopyRefs(number: number, localTips: nil, generation: nil)
        }
        // Tags are left out: no count of a copy's work depends on them.
        let tips = refs.filter { $0.kind != .tag }.map { "\($0.fullName) \($0.target)" }
        if tips != branchTips.tips { branchTips = (tips, branchTips.generation + 1) }
        let local = refs.filter { $0.kind == .local }.map { ($0.name, $0.target) }
        return CopyRefs(
            number: number,
            localTips: Dictionary(local, uniquingKeysWith: { first, _ in first }),
            generation: branchTips.generation
        )
    }

    /// Counts the commits of `branch` that no other branch or remote branch has, in `folder`.
    ///
    /// The count depends on the refs alone, so it is kept by their generation and asked again only once
    /// any branch or remote branch moved.
    func uniqueCommits(of branch: String, in folder: URL, refs: CopyRefs) async throws -> Int {
        let generation = refs.generation
        if let generation, uniqueCommitCounts.generation == generation, let known = uniqueCommitCounts.counts[branch] {
            return known
        }
        let count = try await git.uniqueCommits(branches: [branch], in: folder)
        if let generation {
            if generation > uniqueCommitCounts.generation { uniqueCommitCounts = (generation, [:]) }
            // A count made with older refs than the kept ones is not kept.
            if generation == uniqueCommitCounts.generation { uniqueCommitCounts.counts[branch] = count }
        }
        return count
    }

    /// Reads how `target`, a parent's branch, holds `revision`: all of it in its history, its changes
    /// only, or not.
    ///
    /// The trial merge runs only when the history lacks commits, and its verdict is kept by the commits
    /// of both, so a refresh that finds them unchanged asks git once. Asked by two commits, the whole
    /// answer is kept and git is not asked at all; asked by name, the history is read every time.
    ///
    /// The one rule for whether an agent's copy or child loses anything: Clean up, the removal of
    /// subagents' copies and of merged children all ask it; the trash purge asks git the same
    /// (`GitClient.holds`) before it deletes a branch removed as merged.
    func hold(of revision: String, in target: String) async throws -> ParentHold {
        if ParentHold.isCommit(target), ParentHold.isCommit(revision) {
            return try await hold(ofCommit: revision, inCommit: target)
        }
        let root = model.project.root
        let missing = try await git.commitCount("\(target)..\(revision)", in: root)
        guard missing > 0 else { return .inHistory }
        let refs = try await git.refs(in: root)
        guard let targetTip = ParentHold.commit(of: target, refs: refs),
            let tip = ParentHold.commit(of: revision, refs: refs)
        else { return .lacks(missing: missing) }
        let held = try await holdsChanges(of: tip, in: targetTip)
        return held ? .changes(missing: missing, targetTip: targetTip) : .lacks(missing: missing)
    }

    /// Reads how the commit `target` holds the commit `revision`; the answer is kept by both, as two
    /// commits always give the same one.
    private func hold(ofCommit revision: String, inCommit target: String) async throws -> ParentHold {
        let key = HeldChangesKey(target: target, revision: revision)
        if let known = parentHolds[key] { return known }
        let missing = try await git.commitCount("\(target)..\(revision)", in: model.project.root)
        let hold: ParentHold
        if missing == 0 {
            hold = .inHistory
        } else {
            let held = try await holdsChanges(of: revision, in: target)
            hold = held ? .changes(missing: missing, targetTip: target) : .lacks(missing: missing)
        }
        if parentHolds.count >= Self.heldChangesLimit { parentHolds.removeAll() }
        parentHolds[key] = hold
        return hold
    }

    /// Whether merging the commit `tip` into the commit `targetTip` would change no file, by git's trial
    /// merge or the verdict kept for these two commits.
    private func holdsChanges(of tip: String, in targetTip: String) async throws -> Bool {
        let key = HeldChangesKey(target: targetTip, revision: tip)
        if let known = heldChanges[key] { return known }
        let held = try await git.holdsChanges(targetTip, of: tip, in: model.project.root)
        if heldChanges.count >= Self.heldChangesLimit { heldChanges.removeAll() }
        heldChanges[key] = held
        return held
    }

    /// The project's git, over the client its machine is reached through now.
    private var git: any GitClient {
        model.services.git
    }
}

/// The two commits a trial merge compared: what it says does not change while neither moves.
struct HeldChangesKey: Hashable {
    let target: String
    let revision: String
}
