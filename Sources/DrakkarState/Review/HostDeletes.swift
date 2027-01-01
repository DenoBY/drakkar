import DrakkarModel
import DrakkarProtocol
import Foundation

/// A Delete of its own workspace an agent asked for, which this Mac's host keeps for the end of the agent's turn: what
/// the window knew at the ask.
struct DeferredInHost {
    var workspace: WorkspaceModel
    /// The workspace's tabs at the ask: one opened since is the user's new work, which stays.
    var tabs: Set<UUID>
    /// The branch its Merge goes into, which the notice of a branch that stays names.
    var target: String
    /// The folders whose tabs the window retired for the Delete, under its trash batch, once it did: they are being
    /// removed until the outcome comes, and get their agents back if they stay.
    var retired: (batch: UUID, folders: [URL])?
    /// The record of the workspace of several repositories the Delete takes, which Undo brings back; `nil` for any
    /// other workspace.
    var group: WorkspaceGroup?
    /// True for a Delete the agent asked for with its merge (`merge_workspace` with `delete`): the notice of a
    /// workspace that stays says it was merged.
    var merged = false
}

/// A Delete this Mac's host runs now, as an agent asked for one of a workspace other than its own, as the user
/// confirmed it in the Delete dialog, or after a Merge with Delete after it: what the window did for it once the host
/// asked before the folders go.
struct DeletingInHost {
    var workspace: WorkspaceModel
    /// The record of the workspace of several repositories the Delete takes, as the window knew it; `nil` for any
    /// other workspace.
    var group: WorkspaceGroup?
    /// True for a Delete the user confirmed: no working agent there keeps it, as the user went on.
    var byUser = false
    var byAgent = false
    /// True for the Delete of a subagent's copy of the workspace of several repositories `group`, shown as the row
    /// `workspace`: the record stays.
    var copy = false
    /// The generation of the Delete dialog the user confirmed it in (``ReviewStore/dialogGeneration``); `nil` for an
    /// agent's Delete.
    var dialog: Int?
    /// What that dialog showed: the setups it listed stop once the host's checks passed.
    var shown: DeleteFacts?
    /// The files open in the editor with edits not on disk that the user agreed to lose, by document.
    ///
    /// Those the Delete dialog or the Merge dialog listed; any other keeps the workspace.
    var agreedUnsaved: Set<UUID> = []
    /// What the window did once the host asked, `nil` before it did.
    var retired: Retired?
    /// How it ended, once the host told every client before its answer came: an answer lost after it is no unknown.
    var ended: DeleteEnded?

    /// The folders whose tabs retired for the Delete under its trash batch.
    struct Retired {
        var batch: UUID
        var folders: [URL]
        /// The normalized paths the window marked as being removed for it: another removal may hold the others.
        var marked: Set<String>
        /// The paths it marked so in the stores of the other projects of a workspace of several repositories.
        var elsewhere: [(store: ProjectStore, marked: Set<String>)] = []

        /// Takes back the marks of its folders being removed.
        func unmark(in removals: (any ReviewFinishRemovals)?) {
            removals?.removingWorktrees.subtract(marked)
            for other in elsewhere { other.store.removals.removingWorktrees.subtract(other.marked) }
        }
    }
}

/// Another client's Delete the window retired tabs for: one it asked to run now, by its id, or one at the end of its
/// agent's turn, by the agent's pane, as the host keeps one such Delete per pane.
enum OthersDelete: Hashable {
    case now(UUID)
    case afterTurn(caller: String)

    /// The Delete a client asked to run now as `delete`; else the one the agent of `caller` left to its turn's end.
    init(_ delete: UUID?, caller: String) {
        self = delete.map(Self.now) ?? .afterTurn(caller: caller)
    }
}

/// What the window's part of the hosts' Deletes needs from the app: the places on servers, and Review.
@MainActor
protocol HostDeletesDelegate: AnyObject {
    var placeStores: [ProjectStore] { get }
    var reviews: ReviewCenter? { get }
    func takeRestored(_ restored: TrashRestored, on server: HostID?) async
}

/// The window's part of the Deletes this Mac's host and the servers' hosts run: it answers before their folders go,
/// retiring the tabs there or keeping the workspace, shows how they ended, and opens the retired tabs again.
final class HostDeletes {
    /// Follows what each server's host tells of its Deletes and its trash, by host, with the client it follows through.
    var serverDeleteFollowing: [HostID: (client: HostClient, task: Task<Void, Never>)] = [:]
    let machines: MachineStore
    /// Tells this Mac's host the workspaces the Review dialogs are open about.
    let agentPlacements: AgentPlacements
    /// The trash the Deletes' folders go to.
    let workspaceTrash: WorkspaceTrash
    /// The records of the workspaces of several repositories a merged child may be.
    let workspaceGroups: AppWorkspaceGroups
    /// The open projects and every store.
    let appWindows: AppWindows
    /// The app, which knows the places and Review.
    weak var delegate: (any HostDeletesDelegate)?

    init(
        machines: MachineStore,
        agentPlacements: AgentPlacements,
        workspaceTrash: WorkspaceTrash,
        workspaceGroups: AppWorkspaceGroups,
        appWindows: AppWindows
    ) {
        self.machines = machines
        self.agentPlacements = agentPlacements
        self.workspaceTrash = workspaceTrash
        self.workspaceGroups = workspaceGroups
        self.appWindows = appWindows
    }

    var placeStores: [ProjectStore] { delegate?.placeStores ?? [] }
}

// This Mac's host runs the Delete an agent asked for of its own workspace once the agent's turn is over, one of
// another workspace now (``ReviewFinish/deleteForAgent(_:caller:ask:)``), and the one the user confirmed in the Delete
// dialog (``ReviewFinish/runDeleteInHost(_:key:choice:)``). Before the folders go it asks the window, which retires
// their tabs or keeps the workspace for what only it knows; then it tells how the Delete ended, and the window shows
// it. The end of a Delete the window asked to run now shows through its answer, unless that answer was lost.
extension HostDeletes {
    /// This Mac's host as its Deletes are asked for and followed.
    var hostDeletes: HostWorkspaceDeletes {
        HostWorkspaceDeletes(client: machines.thisMac.client)
    }

    /// The host of the machine of `store` as its Merges and Deletes are asked for: a server's for a place there.
    func hostDeletes(of store: ProjectStore?) -> HostWorkspaceDeletes {
        hostDeletes(on: store?.services)
    }

    /// The host of the server of `store` as its Deletes are kept in its trash; `nil` for this Mac's.
    func serverDeletes(of store: ProjectStore?) -> HostWorkspaceDeletes? {
        serverDeletes(on: store?.services)
    }

    func hostDeletes(on services: StoreServices?) -> HostWorkspaceDeletes {
        serverDeletes(on: services) ?? hostDeletes
    }

    func serverDeletes(on services: StoreServices?) -> HostWorkspaceDeletes? {
        services?.server.map { HostWorkspaceDeletes(client: $0.client) }
    }

    /// Tells this Mac's host the workspaces the Review dialogs are open about.
    func tellDialogs() {
        var dialogs: [String: String] = [:]
        for store in appWindows.allStores {
            guard let open = store.review?.openDialog else { continue }
            dialogs[PathKey.normalized(open.workspace.path)] = open.name
        }
        agentPlacements.tell(dialogs: dialogs)
    }

    /// Follows what this Mac's host tells of its Deletes and its trash.
    func listen() -> Task<Void, Never> {
        let news = hostDeletes.news()
        return Task { [weak self] in
            for await told in news {
                guard let self else { return }
                switch told {
                // Answered at once, in its own task: the host waits for it while the outcome of an earlier
                // Delete is shown.
                case .delete(.retiring(let retiring)): Task { await self.answer(retiring) }
                case .delete(.ended(let ended)): await self.take(ended)
                case .purged(let purge): self.workspaceTrash.trash.took(purge)
                case .restored(let restored): await self.delegate?.takeRestored(restored, on: nil)
                }
            }
        }
    }

    /// Answers the host before the folders of a Delete go: retires their tabs, or keeps the workspace for what only
    /// the window knows.
    func answer(_ retiring: DeleteRetiring) async {
        if let into = retiring.mergedInto { return await answerMergedChild(retiring, into: into) }
        if let id = retiring.delete, let (project, review) = asker(of: id) {
            // The window's own Delete, wherever its Review is: one that is over keeps the workspace, as its answer
            // went or failed and nothing stands for its tabs any more.
            guard review.finish.deletingInHost[id] != nil else {
                await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, kept: Self.deleteOver))
                return
            }
            await answerOwn(retiring, id: id, in: project, review: review)
            return
        }
        if retiring.isAgreedOnDevice == true {
            await appWindows.projectOrMember(at: retiring.project)?.openReview()?.finish.stopSetups(
                in: retiring.folders
            )
        }
        // At the end of an agent's turn, or another client's Delete: the window keeps what only it knows.
        let kept =
            retiring.isAgreedOnDevice == true
            ? keepsAgreed(retiring) : retiring.group == nil ? keeps(retiring) : keepsGroup(retiring)
        if kept == nil, let project = appWindows.projectOrMember(at: retiring.project) {
            let keys = Set(retiring.folders.map(PathKey.normalized))
            // Being removed now: a Merge, Delete or setup of it waits for the outcome (``take(_:)``).
            let asked = retiring.delete == nil ? project.review?.finish.deferredInHost[retiring.caller] : nil
            if asked != nil {
                project.removals.finishingByUser.insert(PathKey.normalized(retiring.workspace))
                project.removals.removingWorktrees.formUnion(keys)
                project.review?.finish.deferredInHost[retiring.caller]?.retired = (retiring.batch, retiring.folders)
            } else {
                // Another client's: what retires for it comes back should it keep the workspace.
                let other = OthersDelete(retiring.delete, caller: retiring.caller)
                project.openReview()?.finish.retiredForOthers[other] = (retiring.batch, retiring.folders)
            }
            if retiring.group == nil {
                retire(keys, batch: retiring.batch, in: project)
            } else {
                retireGroup(keys, batch: retiring.batch)
            }
        }
        await hostDeletes.retired(DeleteRetiredParams(id: retiring.id, refusal: kept))
    }

    /// Why the window keeps a workspace when the host asks before the folders of a Delete the window asked for that is
    /// over for it: it no longer waits for that Delete's answer.
    static let deleteOver = "The Delete that asked is over."

    /// The Review that asked this Mac's host to run the Delete `id` now, `nil` when none did: another client asked.
    private func review(thatAsked id: UUID) -> ReviewStore? {
        asker(of: id)?.review
    }

    private func asker(of id: UUID) -> (project: ProjectStore, review: ReviewStore)? {
        for project in appWindows.allStores {
            if let review = project.review, review.finish.askedInHost.contains(id) { return (project, review) }
        }
        return nil
    }

    /// Answers the host before the folders of a Delete the window asked it to run now go: retires their tabs unless
    /// the workspace left the list, a setup started there or, for an agent's Delete, a copy inside it is open in a tab
    /// or an agent there works; a Delete the user confirmed also stays once its dialog closed, and closes it otherwise.
    private func answerOwn(_ retiring: DeleteRetiring, id: UUID, in project: ProjectStore, review: ReviewStore) async {
        let keys = Set(retiring.folders.map(PathKey.normalized))
        if let own = review.finish.deletingInHost[id], own.group != nil {
            return await answerOwnGroup(retiring, own, id: id, in: project, review: review)
        }
        // What agents left running there is stopped by now: a notice of meanwhile is not this Delete's.
        review.notice = nil
        // The dialog showed the setups that run there and the user went on: they end now that the host's checks
        // passed, before the tabs retire.
        if let own = review.finish.deletingInHost[id], let shown = own.shown, review.dialogGeneration == own.dialog,
            review.isCurrent(own.workspace)
        {
            await review.finish.stopSetups(in: shown)
        }
        // Re-check after await: the dialog may have closed, or the workspace gone, meanwhile.
        let own = review.finish.deletingInHost[id]
        let kept = own.flatMap { keepsOwn(retiring, $0, in: project, review: review) }
        if kept == nil {
            // The dialog's Delete starts: the dialog closes, as the user agreed to what it showed.
            if own?.dialog != nil { review.closeDialog() }
            // Being removed now: a setup there waits for the outcome. Only the paths this Delete adds: another removal
            // may hold some of them too.
            let marked = keys.subtracting(project.removals.removingWorktrees)
            project.removals.removingWorktrees.formUnion(marked)
            review.finish.deletingInHost[id]?.retired = DeletingInHost.Retired(
                batch: retiring.batch,
                folders: retiring.folders,
                marked: marked
            )
            retire(keys, batch: retiring.batch, in: project)
        }
        await hostDeletes(of: project).retired(DeleteRetiredParams(id: retiring.id, refusal: kept))
    }

    /// Answers the host before the folders of the window's own Delete of a workspace of several repositories go: retires
    /// the tabs in every project, unless the workspace left the list, a project is being added to it, a setup started
    /// there or, for an agent's Delete, an agent there works.
    private func answerOwnGroup(
        _ retiring: DeleteRetiring,
        _ own: DeletingInHost,
        id: UUID,
        in project: ProjectStore,
        review: ReviewStore
    ) async {
        let keys = Set(retiring.folders.map(PathKey.normalized))
        let stores = machineStores(of: project)
        let name = own.workspace.name
        let kept: DeleteRefusal?
        if own.copy {
            // A subagent's copy: its row is current while it stands for the copy; the record stays, so an Add goes on.
            kept =
                project.agentCopies.isGroupCopy(own.workspace)
                ? project.removals.removalHold(of: own.workspace, folders: retiring.folders, checking: .running)
                    .map { DeleteRefusal($0, of: name) }
                : DeleteRefusal(reason: RemovalSnapshot.changedMeanwhile)
        } else if !review.isCurrent(own.workspace) {
            kept = DeleteRefusal(reason: RemovalSnapshot.changedMeanwhile)
        } else {
            // The Add would keep the record of a workspace gone. No dialog of a workspace of several repositories lists
            // edits in the editor: they keep it. Nor did one agree to stop an agent: read right before the tabs retire.
            let checks: RemovalChecks = own.byUser ? [.running, .unsaved] : [.running, .unsaved, .workingAgent]
            kept =
                project.removals.removalHold(
                    of: own.workspace,
                    folders: retiring.folders,
                    group: retiring.group,
                    checking: checks,
                    agreedUnsaved: own.agreedUnsaved
                )
                .map { DeleteRefusal($0, of: name) }
        }
        if kept == nil {
            // Being removed now: a setup there waits for the outcome, in every project's store. Only the paths this
            // Delete adds.
            let marked = keys.subtracting(project.removals.removingWorktrees)
            project.removals.removingWorktrees.formUnion(marked)
            var retired = DeletingInHost.Retired(batch: retiring.batch, folders: retiring.folders, marked: marked)
            for store in stores.all where store !== project {
                let added = keys.subtracting(store.removals.removingWorktrees)
                store.removals.removingWorktrees.formUnion(added)
                retired.elsewhere.append((store, added))
            }
            review.finish.deletingInHost[id]?.retired = retired
            retireGroup(keys, batch: retiring.batch, in: stores.tabbed)
        }
        await hostDeletes(of: project).retired(DeleteRetiredParams(id: retiring.id, refusal: kept))
    }

    /// Retires the tabs of the folders of a workspace of several repositories at the normalized paths `keys` in every
    /// project before they go, under the trash batch `batch`: its agent runs in the folder and writes into every
    /// project; Review forgets the copies there once the folder is gone.
    func retireGroup(_ keys: Set<String>, batch: UUID, in stores: [ProjectStore]? = nil) {
        for store in stores ?? appWindows.projects { store.tabState.retireTabs(at: keys, batch: batch) }
    }

    /// The stores of the machine `project` is on, which a Delete there touches: every store that reads its projects,
    /// and those whose tabs show its panes; this Mac's, or the places of one server.
    func machineStores(of project: ProjectStore) -> (all: [ProjectStore], tabbed: [ProjectStore]) {
        guard let host = project.services.server?.id else { return (appWindows.allStores, appWindows.projects) }
        let places = placeStores.filter { $0.services.server?.id == host }
        return (places, places)
    }

    /// Why the window keeps the workspace of its own Delete `own` when the host asks before its folders go, `nil` when
    /// they may go.
    private func keepsOwn(
        _ retiring: DeleteRetiring,
        _ own: DeletingInHost,
        in project: ProjectStore,
        review: ReviewStore
    ) -> DeleteRefusal? {
        // It went from the list meanwhile: nothing is removed under the window's feet.
        if !review.isCurrent(own.workspace) { return DeleteRefusal(reason: RemovalSnapshot.changedMeanwhile) }
        // Once the dialog closed or changed meanwhile, the Delete is not the one the user agreed to.
        if let generation = own.dialog, review.dialogGeneration != generation {
            return DeleteRefusal(reason: ReviewFinish.dialogClosed)
        }
        // The host reads the tabs from where it placed the panes: one opened in a copy since may be missing there. The
        // dialog listed the copies the Delete takes and the user agreed to close their tabs; not one made since.
        let agreed = own.dialog != nil
        if let copy = Self.tabbedCopy(
            inside: retiring.workspace,
            folders: retiring.folders,
            in: project,
            agreed: agreed
        ) {
            return DeleteRefusal(reason: Self.copyInTab(copy))
        }
        // Nor may a setup have started there (an agent's run_workspace_setup). Edits in the editor go with the tabs:
        // only those a dialog listed were agreed to, read right before they close. No dialog agreed to stop an agent,
        // nor did the user merge it in the Merge dialog: read right before the tabs retire, as a prompt typed since the
        // checks would start a turn there.
        let checks: RemovalChecks =
            own.dialog == nil && !own.byUser ? [.running, .unsaved, .workingAgent] : [.running, .unsaved]
        return project.removals.removalHold(
            of: own.workspace,
            folders: retiring.folders,
            checking: checks,
            agreedUnsaved: own.agreedUnsaved
        )
        .map { DeleteRefusal($0, of: own.workspace.name) }
    }

    /// Retires the tabs of the folders at the normalized paths `keys` before they go, under the trash batch `batch`;
    /// Review forgets the copies there once their folders are gone, as the host may yet keep them.
    func retire(_ keys: Set<String>, batch: UUID, in project: ProjectStore) {
        // Agents must not keep running in folders that are about to disappear.
        project.tabState.retireTabs(at: keys, batch: batch)
        if let review = project.review, let target = review.target, keys.contains(PathKey.normalized(target.path)) {
            review.pick(project.tabState.shownCopy)
        }
    }

    /// Why the window keeps the workspace of `retiring` from the Delete: what the user started there since the ask, a
    /// Merge or Delete of it under way, unsent review notes, a setup that runs there; `nil` when it may go.
    private func keeps(_ retiring: DeleteRetiring) -> DeleteRefusal? {
        guard let project = appWindows.projectOrMember(at: retiring.project), let review = project.openReview(),
            let workspace = project.workspace(spelledAnyWay: retiring.workspace)
        else { return nil }
        let checks: RemovalChecks = [.reviewBusy, .finishing, .running, .unsaved]
        if let hold = project.removals.removalHold(of: workspace, folders: retiring.folders, checking: checks) {
            return DeleteRefusal(hold, of: workspace.name)
        }
        // Another client's Delete now is none of the window's deferred ones, whatever pane asked.
        let asked = retiring.delete == nil ? review.finish.deferredInHost[retiring.caller] : nil
        let tabs = asked?.tabs ?? Set(project.tabs(for: workspace).map(\.id))
        if let hold = review.finish.keepsAfterTurn(workspace, tabs: tabs, paneID: retiring.caller) {
            return DeleteRefusal(hold, of: workspace.name)
        }
        if let copy = Self.tabbedCopy(inside: workspace.path, folders: retiring.folders, in: project) {
            return DeleteRefusal(reason: Self.copyInTab(copy))
        }
        let notes = review.notebook.notes(of: workspace).count
        return notes > 0 ? DeleteRefusal(.unsentNotes(notes), of: workspace.name) : nil
    }

    /// Why the window keeps the workspace of `retiring` from the Delete the user agreed to on a device: what the device
    /// could not show; `nil` when it may go.
    private func keepsAgreed(_ retiring: DeleteRetiring) -> DeleteRefusal? {
        guard let project = appWindows.projectOrMember(at: retiring.project), let review = project.openReview(),
            let workspace = project.workspace(spelledAnyWay: retiring.workspace)
        else { return nil }
        let hold = project.removals.removalHold(
            of: workspace,
            folders: retiring.folders,
            group: retiring.group,
            checking: [.reviewBusy, .finishing, .running, .unsaved]
        )
        if let hold = hold ?? review.openDialogName(of: workspace).map(WorkspaceHold.openDialog) {
            return DeleteRefusal(hold, of: workspace.name)
        }
        guard retiring.group == nil else { return nil }
        let unlisted = Self.tabbedCopy(
            inside: workspace.path,
            folders: retiring.folders,
            in: project,
            agreed: true
        )
        return unlisted.map { DeleteRefusal(reason: Self.copyInTab($0)) }
    }

    /// Why the window keeps the workspace of several repositories of `retiring` from a Delete it did not ask for: what
    /// the user started there since the ask, a Merge or Delete of it under way, its creation, or a removal, setup or
    /// teardown that runs in its folders; `nil` when it may go.
    private func keepsGroup(_ retiring: DeleteRetiring) -> DeleteRefusal? {
        guard let project = appWindows.projectOrMember(at: retiring.project), let review = project.openReview(),
            let workspace = project.workspace(spelledAnyWay: retiring.workspace)
        else { return nil }
        // The Add would keep the record of a workspace gone.
        let hold = project.removals.removalHold(
            of: workspace,
            folders: retiring.folders,
            group: retiring.group,
            checking: [.reviewBusy, .finishing, .running, .unsaved]
        )
        if let hold { return DeleteRefusal(hold, of: workspace.name) }
        let asked = retiring.delete == nil ? review.finish.deferredInHost[retiring.caller] : nil
        let tabs = asked?.tabs ?? Set(project.tabs(for: workspace).map(\.id))
        return review.finish.keepsAfterTurn(workspace, tabs: tabs, paneID: retiring.caller).map {
            DeleteRefusal($0, of: workspace.name)
        }
    }

    /// The folder name of a copy inside the workspace at `workspace` that a tab of `project` is open in: one of the
    /// Delete's `folders`, or one nested in the workspace that the Delete did not list, as one made since; `nil` when
    /// none is.
    ///
    /// A tab in a copy inside is another agent's work, which only the Delete dialog agrees to close: with `agreed`, the
    /// dialog's Delete passes the copies it listed.
    private static func tabbedCopy(
        inside workspace: URL,
        folders: [URL],
        in project: ProjectStore,
        agreed: Bool = false
    ) -> String? {
        let key = PathKey.normalized(workspace)
        let listed = Set(folders.map(PathKey.normalized)).subtracting([key])
        let tabbed = project.tabs.first { tab in
            let folder = PathKey.normalized(tab.workspacePath)
            if listed.contains(folder) { return !agreed }
            return PathKey.isStrictlyInside(folder, key)
        }
        return tabbed?.workspacePath.lastPathComponent
    }

    /// Why a Delete keeps a workspace with the copy `name` inside it open in a tab.
    private static func copyInTab(_ name: String) -> String {
        "\(name) is open in a tab. Delete it from Review to confirm."
    }

    /// Takes the end of a Delete the window asked to run now: shows it only when the Delete's answer was lost, and
    /// keeps it for one still awaited, whose answer may be lost after it.
    ///
    /// - Returns: False when the end is not of the window's own Delete.
    private func takeOwn(_ ended: DeleteEnded) async -> Bool {
        guard let id = ended.delete, let review = review(thatAsked: id) else { return false }
        await take(ended, id: id, askedBy: review)
        return true
    }

    /// Takes the end of the Delete `id` that `review` asked to run now.
    private func take(_ ended: DeleteEnded, id: UUID, askedBy review: ReviewStore) async {
        if review.finish.deletingInHost[id] != nil {
            review.finish.deletingInHost[id]?.ended = ended
            return
        }
        // Its answer came, or was lost: nothing of it is told any more.
        review.finish.askedInHost.remove(id)
        if let late = review.finish.unknownInHost.removeValue(forKey: id) {
            await review.finish.takeLate(ended, of: late)
        }
    }

    /// Forgets the deferred Delete `ended` ends, and the marks of its folders being removed.
    ///
    /// - Returns: What the window knew at its ask; `nil` for another client's Delete now, whatever pane asked, and for
    ///   one the window did not defer.
    private func endDeferred(_ ended: DeleteEnded, in project: ProjectStore, review: ReviewStore) -> DeferredInHost? {
        guard ended.delete == nil, let asked = review.finish.deferredInHost.removeValue(forKey: ended.caller) else {
            return nil
        }
        if let retired = asked.retired {
            project.removals.finishingByUser.remove(PathKey.normalized(ended.workspace))
            project.removals.removingWorktrees.subtract(retired.folders.map(PathKey.normalized))
        }
        return asked
    }

    /// Shows how a Delete the host ran ended, as the window's own did: a plain success says nothing.
    ///
    /// The end of a Delete the window asked to run now shows through its answer: only one whose answer was lost shows
    /// here.
    func take(_ ended: DeleteEnded) async {
        if ended.mergedInto != nil { return await takeMerged(ended) }
        if await takeOwn(ended) { return }
        guard let project = appWindows.projectOrMember(at: ended.project), let review = project.openReview() else {
            return
        }
        let asked = endDeferred(ended, in: project, review: review)
        if let asked, let group = asked.group, let removal = ended.group {
            return await review.groupFinish.showAfterTurn(
                removal,
                of: asked.workspace,
                group: group,
                retired: asked.retired?.folders
            )
        }
        await take(ended, asked: asked, in: project, review: review)
    }

    /// Shows how a Delete the host ran ended that is not the window's own Delete of a workspace of several
    /// repositories: `asked` is what the window knew at the ask of one it deferred, `nil` for another client's.
    private func take(_ ended: DeleteEnded, asked: DeferredInHost?, in project: ProjectStore, review: ReviewStore)
        async
    {
        let other = review.finish.retiredForOthers.removeValue(forKey: OthersDelete(ended.delete, caller: ended.caller))
        let retired = asked?.retired ?? other
        let workspace = project.workspace(spelledAnyWay: ended.workspace)
        // Carried before the folder went or the workspace stayed, as the window's own Delete carried with its notice.
        if let carried = ended.carried {
            project.agentCopies.showCarry(carried.carry, of: ended.workspace, name: ended.name, base: carried.base)
        }
        switch ended.outcome {
        case .kept(let refusal):
            // Kept after its tabs retired: its agents are stopped agents there again.
            if let retired { await restoreRetiredTabs(batch: retired.batch, in: retired.folders) }
            // It went meanwhile, or its tab with it: nothing to tell; nor of another client's Delete, which tells it.
            guard workspace != nil, ended.delete == nil else { return }
            review.finish.showKept(ended.name, refusal, merged: asked?.merged ?? false)
        case .removed(let result, let batch):
            workspaceTrash.trash.keepElsewhere(result.trashed, batch: batch)
            project.removals.noteRemoval(result)
            review.forgetRemoved(result)
            // The branch the host measured the work against at the end, as the branch that stays was kept for it.
            let target = ended.target ?? asked?.target ?? project.main.branch ?? "HEAD"
            review.notice = nil
            let gone = review.finish.report(
                result,
                name: ended.name,
                target: target,
                byAgent: !ended.caller.isEmpty,
                undo: nil
            )
            if gone, case .deleted(let title, let detail, let kind, let output, _)? = review.notice {
                let plain = (kind == .byUser || kind == .byAgent) && detail.isEmpty
                review.notice =
                    plain
                    ? nil
                    : .deleted(title: title, detail: detail, kind: kind, output: output, undo: nil)
            }
            if gone {
                let undo = workspaceTrash.trash.keeps(batch) ? batch : nil
                let wasMerged = asked?.merged == true || workspace?.isMerged == true
                project.noteWorkspaceDeleted(at: PathKey.normalized(ended.workspace), batch: undo, wasMerged: wasMerged)
            }
            await project.refreshGit()
            // A folder that stayed keeps its agents, stopped.
            await restoreRetiredTabs(batch: batch, in: ended.folders)
            if review.target != nil { review.reload() }
        }
    }
}

// The server of a place runs the Delete its Review asked for as this Mac's host runs the window's own: it asks before
// the folders go, then tells every client how it ended, which ``TabPlaces/followList()`` hands over here.
extension HostDeletes {
    /// Answers the server of the place `store` before the folders of a Delete its Review asked to run now go, as
    /// ``answer(_:)`` answers this Mac's host for the window's own.
    ///
    /// - Returns: False when the place's Review did not ask for that Delete.
    func answerPlace(_ retiring: DeleteRetiring, of store: ProjectStore) async -> Bool {
        guard retiring.mergedInto == nil, let id = retiring.delete, let review = store.review,
            review.finish.askedInHost.contains(id)
        else { return false }
        // One that is over keeps the workspace: its answer went or failed, and nothing stands for its tabs any more.
        guard review.finish.deletingInHost[id] != nil else {
            await hostDeletes(of: store).retired(DeleteRetiredParams(id: retiring.id, kept: Self.deleteOver))
            return true
        }
        await answerOwn(retiring, id: id, in: store, review: review)
        return true
    }

    /// Takes the end of a Delete the server of the place `store` ran that the place's Review asked to run now: one
    /// whose answer was lost shows how it went in place of the notice that it may be deleted.
    func takePlace(_ ended: DeleteEnded, of store: ProjectStore) async {
        guard ended.mergedInto == nil, let id = ended.delete, let review = store.review,
            review.finish.askedInHost.contains(id)
        else { return }
        await take(ended, id: id, askedBy: review)
    }
}

extension HostDeletes: ProjectDeletesApp {}
