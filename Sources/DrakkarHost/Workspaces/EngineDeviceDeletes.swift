import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol DeviceDeletesEngine: ToolProjectEngine {
    var deviceDeletes: EngineDeviceDeletes { get }
    var agentsInPanes: [AgentRecord] { get }

    func turnEntry(of agentID: String) -> AgentTurns.Entry?
    func publish(_ body: HostEventBody, key: String)
    func runningSetups() -> [String: RunningSetup]

    func askWindow(_ tell: WindowAsk.TellDelete) async throws(DeleteRefusal) -> DeleteInWindow
    func deleteRequest(of workspace: ToolWorkspace, in project: ToolProject) async -> WorkspaceDeleteRequest?
    func groupDeleteTold(of group: WorkspaceGroup) async -> (group: GroupDeleteTold, folder: DeleteTold)
    func deleteFacts(_ request: WorkspaceDeleteRequest) async -> DeleteFactsAnswer
    func groupDeleteFacts(_ request: GroupDeleteRequest) async -> GroupDeleteFactsAnswer
    func deleteAsAgreed(_ params: WorkspaceDeleteParams, origin: String) async -> DeleteDone
    func groupDeleteAsAgreed(_ params: GroupDeleteParams, origin: String) async -> GroupDeleteDone
    func noteUndoneInBacklog(of project: URL, batch: UUID) async
}

enum DeleteInWindow {
    case told(WindowAnswer.ToldDelete)
    case notShown(branch: BranchChoice?)
}

/// The Deletes of workspaces a client without the machine's paths asks for: it sees what a Delete takes in numbers and
/// names, and agrees to it by the key of what it saw.
final class EngineDeviceDeletes {
    typealias Found = WorkspaceAddresses.Found

    private enum Shown {
        case workspace(DeleteDialogFacts)
        case group(GroupDeleteDialogFacts)

        var key: String {
            switch self {
            case .workspace(let facts): facts.key
            case .group(let facts): facts.key
            }
        }

        var consent: DeleteConsent {
            switch self {
            case .workspace(let facts):
                DeleteConsent(
                    of: facts.snapshot,
                    defaultChoice: facts.defaultChoice,
                    losesUnlistedWork: !facts.lostAgentFiles.isEmpty
                )
            case .group(let facts):
                DeleteConsent(of: facts.read, defaultChoice: facts.defaultChoice)
            }
        }
    }

    private struct Dialog {
        var workspace: String
        var shown: Shown
        var facts: WorkspaceDeleteFacts
    }

    private struct Told {
        var request: WindowAnswer.ToldDelete.Request
        var hold: WorkspaceHold?
        var unsentNotes: Int
    }

    private struct Deleted {
        var id: UUID
        var group: (record: WorkspaceGroup, told: GroupDeleteTold)?

        init(id: UUID, group: (record: WorkspaceGroup, told: GroupDeleteTold)? = nil) {
            self.id = id
            self.group = group
        }
    }

    private static let mostKept = 64

    private var dialogs: [Dialog] = []
    private var deleted: [Deleted] = []

    func facts(of found: Found, unsentNotes: Int, on engine: isolated some DeviceDeletesEngine)
        async throws(HostError) -> WorkspaceDeleteFactsAnswer
    {
        try Self.checkDeletable(found.workspace)
        do throws(DeleteRefusal) {
            let told = try await told(of: found, unsentNotes: unsentNotes, on: engine)
            return .facts(show(try await read(told.request, on: engine), of: found, told, on: engine))
        } catch {
            return .refused(error.reason)
        }
    }

    private static func checkDeletable(_ workspace: ToolWorkspace) throws(HostError) {
        guard workspace.isWorkspace else { throw .notFound }
    }

    /// The Delete as the Mac's window tells it, which knows the squashed merges and the user's settings; as the engine
    /// does where no window shows the workspace.
    private func told(of found: Found, unsentNotes: Int, on engine: isolated some DeviceDeletesEngine)
        async throws(DeleteRefusal) -> Told
    {
        let ask = WindowAsk.TellDelete(
            id: UUID(),
            project: found.project.root,
            workspace: found.workspace.path
        )
        let branch: BranchChoice?
        switch try await engine.askWindow(ask) {
        case .told(let told): return Told(request: told.request, hold: told.hold, unsentNotes: unsentNotes)
        case .notShown(let choice): branch = choice
        }
        guard let group = found.workspace.group else {
            guard var request = await engine.deleteRequest(of: found.workspace, in: found.project) else {
                throw DeleteRefusal(reason: WorkspaceTools.notLaidOut(found.project))
            }
            if let branch { request.told.branchChoice = branch }
            return Told(request: .workspace(request), unsentNotes: unsentNotes)
        }
        var told = await engine.groupDeleteTold(of: group).group
        if let branch { told.branchChoice = branch }
        let setups = engine.runningSetups()
        for index in told.members.indices {
            told.members[index].runningSetups = setups.mapValues(\.command)
            told.members[index].runningFullSetups = setups.filter(\.value.isFull).map(\.key)
        }
        let request = GroupDeleteRequest(group: group.id, caller: "", told: told)
        return Told(request: .group(request), unsentNotes: unsentNotes)
    }

    private func read(
        _ request: WindowAnswer.ToldDelete.Request,
        on engine: isolated some DeviceDeletesEngine
    ) async throws(DeleteRefusal) -> Shown {
        switch request {
        case .workspace(let request):
            switch await engine.deleteFacts(request) {
            case .facts(let facts): return .workspace(facts)
            case .refused(let refusal): throw refusal
            }
        case .group(let request):
            switch await engine.groupDeleteFacts(request) {
            case .facts(let facts): return .group(facts)
            case .refused(let refusal): throw refusal
            }
        }
    }

    private func show(
        _ shown: Shown,
        of found: Found,
        _ told: Told,
        on engine: isolated some DeviceDeletesEngine
    ) -> WorkspaceDeleteFacts {
        let facts = facts(of: shown, found, told, on: engine)
        dialogs.removeAll { $0.shown.key == shown.key }
        dialogs.append(Dialog(workspace: found.workspace.key, shown: shown, facts: facts))
        if dialogs.count > Self.mostKept { dialogs.removeFirst() }
        return facts
    }

    private func facts(
        of shown: Shown,
        _ found: Found,
        _ told: Told,
        on engine: isolated some DeviceDeletesEngine
    ) -> WorkspaceDeleteFacts {
        let consent = shown.consent
        let snapshots: [RemovalSnapshot]
        let repositories: [WorkspaceDeleteFacts.Repository]
        var agentFileEdits = 0
        switch shown {
        case .workspace(let facts):
            snapshots = [facts.snapshot]
            repositories = [
                WorkspaceDeleteFacts.Repository(
                    name: found.project.name,
                    facts.snapshot,
                    target: facts.target,
                    unmergedCommits: facts.unmergedCommits
                )
            ]
            agentFileEdits = facts.lostAgentFiles.reduce(0) { $0 + ($1.edits.count ?? 1) }
        case .group(let facts):
            snapshots = facts.read.removals.map(\.snapshot)
            repositories = facts.read.removals.map { part in
                WorkspaceDeleteFacts.Repository(
                    name: part.repository,
                    part.snapshot,
                    target: part.base,
                    unmergedCommits: part.snapshot.targetMember?.uniqueCommits ?? 0
                )
            }
        }
        let members = snapshots.flatMap(\.members)
        let holds = members.flatMap(\.busy)
        let folders = Set(members.map { PathKey.normalized($0.path) } + [found.workspace.key])
        return WorkspaceDeleteFacts(
            key: shown.key,
            name: found.workspace.name,
            repositories: repositories,
            agents: engine.agents(in: folders).map {
                WorkspaceDeleteFacts.Agent(agentID: $0.id, isBusy: $0.isBusy)
            },
            setups: holds.compactMap { if case .setup = $0 { WorkspaceDeleteFacts.unnamedSetup } else { nil } },
            programs: holds.compactMap(\.program),
            agentWorktrees: members.count - snapshots.count,
            agentFileEdits: agentFileEdits,
            unsentNotes: told.unsentNotes,
            losesWork: consent.needsWorkTick,
            unmergedBranch: consent.branchTick.map { tick in
                WorkspaceDeleteFacts.UnmergedBranch(
                    name: tick.branch,
                    lostCommits: tick.commits,
                    isOfEveryRepository: tick.scope == .everyProject
                )
            },
            obstacle: consent.blocked ?? told.hold?.sentence(of: found.workspace.name)
        )
    }

    func delete(
        _ found: Found,
        agreed: WorkspaceDeleteAgreement,
        unsentNotes: Int,
        origin: String,
        on engine: isolated some DeviceDeletesEngine
    ) async throws(HostError) -> WorkspaceDeleteAnswer {
        try Self.checkDeletable(found.workspace)
        do throws(DeleteRefusal) {
            let told = try await told(of: found, unsentNotes: unsentNotes, on: engine)
            return try await delete(found, agreed: agreed, told, origin: origin, on: engine)
        } catch {
            return .kept(error.reason)
        }
    }

    private func delete(
        _ found: Found,
        agreed: WorkspaceDeleteAgreement,
        _ told: Told,
        origin: String,
        on engine: isolated some DeviceDeletesEngine
    ) async throws(DeleteRefusal) -> WorkspaceDeleteAnswer {
        if let hold = told.hold { return .kept(hold.sentence(of: found.workspace.name)) }
        let dialog = dialogs.first { $0.shown.key == agreed.key && $0.workspace == found.workspace.key }
        guard let dialog else {
            let now = try await read(told.request, on: engine)
            return .asksAgain(show(now, of: found, told, on: engine), because: nil)
        }
        let shown = dialog.shown
        var consent = shown.consent
        consent.set(.work, to: agreed.losesWork)
        consent.set(.branch, to: agreed.losesBranch)
        if let blocked = consent.blocked { return .kept(blocked) }
        let now = facts(of: shown, found, told, on: engine)
        let change = now.change(since: dialog.facts)
        guard consent.canDelete, change == nil else {
            return .asksAgain(show(shown, of: found, told, on: engine), because: change)
        }
        let asked = Asked(found: found, told: told, choice: consent.choice, origin: origin)
        switch (told.request, shown) {
        case (.workspace(let request), .workspace(let facts)): return await run(request, facts, asked, on: engine)
        case (.group(let request), .group(let facts)): return await run(request, facts, asked, on: engine)
        case (.workspace, .group), (.group, .workspace): return .kept(RemovalSnapshot.changedMeanwhile)
        }
    }

    private struct Asked {
        var found: Found
        var told: Told
        var choice: RemovalChoice
        var origin: String
    }

    private func run(
        _ request: WorkspaceDeleteRequest,
        _ facts: DeleteDialogFacts,
        _ asked: Asked,
        on engine: isolated some DeviceDeletesEngine
    ) async -> WorkspaceDeleteAnswer {
        let confirmed = DeleteConfirmation(
            key: facts.key,
            snapshot: facts.snapshot,
            lostAgentFiles: facts.lostAgentFiles,
            choice: asked.choice
        )
        let params = WorkspaceDeleteParams(request: request, id: UUID(), confirmed: confirmed)
        let done = await engine.deleteAsAgreed(params, origin: asked.origin)
        if let approval = done.approval {
            let now = show(.workspace(approval.facts), of: asked.found, asked.told, on: engine)
            return .asksAgain(now, because: approval.change)
        }
        switch done.outcome {
        case .kept(let refusal): return .kept(refusal.reason)
        case .removed(let result, let batch):
            if let reason = result.stopReason, result.trashed.isEmpty { return .kept(reason) }
            deleted.append(Deleted(id: batch))
            return await tell(result, batch, of: asked.found, keptBranch: done.keptBranch, on: engine)
        }
    }

    private func run(
        _ request: GroupDeleteRequest,
        _ facts: GroupDeleteDialogFacts,
        _ asked: Asked,
        on engine: isolated some DeviceDeletesEngine
    ) async -> WorkspaceDeleteAnswer {
        let confirmed = GroupDeleteConfirmation(key: facts.key, read: facts.read, choice: asked.choice)
        let params = GroupDeleteParams(request: request, id: UUID(), confirmed: confirmed)
        let done = await engine.groupDeleteAsAgreed(params, origin: asked.origin)
        if let approval = done.approval {
            let now = show(.group(approval.facts), of: asked.found, asked.told, on: engine)
            return .asksAgain(now, because: approval.change)
        }
        switch done.outcome {
        case .deferred: return .kept(RemovalSnapshot.changedMeanwhile)
        case .kept(let refusal): return .kept(refusal.reason)
        case .removed(let removal):
            let result = removal.combined
            let leftover = removal.leftover
            if let reason = result.stopReason ?? leftover, result.trashed.isEmpty { return .kept(reason) }
            deleted.append(Deleted(id: removal.batch, group: (facts.group, request.told)))
            return await tell(
                result,
                removal.batch,
                of: asked.found,
                keptBranch: done.keptBranch,
                leftover: leftover,
                on: engine
            )
        }
    }

    private func tell(
        _ result: RemovalResult,
        _ batch: UUID,
        of found: Found,
        keptBranch: String?,
        leftover: String? = nil,
        on engine: isolated some DeviceDeletesEngine
    ) async -> WorkspaceDeleteAnswer {
        if deleted.count > Self.mostKept { deleted.removeFirst() }
        let hasUndo = await engine.deleter.trash.keeps(batch)
        return .deleted(
            DeletedWorkspace(
                id: batch,
                name: found.workspace.name,
                undoSeconds: hasUndo ? Int(EngineTrash.undoWindow.components.seconds) : nil,
                keptBranch: result.branchThatStayed ?? keptBranch,
                leftover: result.stopReason ?? leftover ?? result.branchFailure
            )
        )
    }

    func undo(_ id: UUID, on engine: isolated some DeviceDeletesEngine) async throws(HostError)
        -> WorkspaceUndoAnswer
    {
        guard let deleted = deleted.first(where: { $0.id == id }) else { throw .notFound }
        guard let undone = await engine.deleter.trash.undo(id) else { return .over }
        var projects = Set(undone.records.map(\.projectRoot)).sorted().map {
            URL(filePath: $0, directoryHint: .isDirectory)
        }
        var folders = undone.records.map { URL(filePath: $0.originalPath, directoryHint: .isDirectory) }
        var isWhole = undone.failures.isEmpty
        var owner = projects.first
        if let group = deleted.group {
            isWhole = await engine.deleter.restoreGroup(group.record, told: group.told) && isWhole
            if isWhole { await engine.groups.apply(WorkspaceGroupsChange(put: [group.record], removed: [])) }
            engine.publish(
                .changed(.workspaces, kind: WorkspaceGroupStore.changeKind, origin: nil),
                key: group.record.id.uuidString
            )
            folders.append(group.record.folder)
            owner = group.record.root
            if !projects.contains(group.record.root) { projects.append(group.record.root) }
        }
        for project in projects { await engine.lists.readAgain(project) }
        if isWhole, let owner { await engine.noteUndoneInBacklog(of: owner, batch: id) }
        engine.publish(
            .trashRestored(TrashRestored(batch: id, projects: projects, folders: folders, isWhole: isWhole)),
            key: id.uuidString
        )
        guard !isWhole else { return .restored }
        let reasons = undone.failures.map { "\($0.record.name): \($0.reason)" }
        return .notRestored(reasons.isEmpty ? [DeleteWords.projectMissing] : reasons)
    }
}

extension HostEngine: DeviceDeletesEngine {
    func askWindow(_ tell: WindowAsk.TellDelete) async throws(DeleteRefusal) -> DeleteInWindow {
        switch await windowAsks.ask(.tellDelete(tell), on: self) {
        case .nobody: return .notShown(branch: nil)
        case .told(.deleteTold(let told)): return .told(told)
        case .told(.deleteOfWorkspaceNotShown(let branch)): return .notShown(branch: branch)
        case .told(.deleteNotTold(let reason)): throw DeleteRefusal(reason: reason)
        case .told, .silent: throw DeleteRefusal(reason: "Drakkar on your Mac didn't answer. Try again in a moment.")
        }
    }

    func deleteRequest(of workspace: ToolWorkspace, in project: ToolProject) async -> WorkspaceDeleteRequest? {
        await WorkspaceTools().deleteRequest(of: workspace, in: project, caller: "", on: self)
    }

    func deleteAsAgreed(_ params: WorkspaceDeleteParams, origin: String) async -> DeleteDone {
        await removals.deleteNow(params, origin: origin, isAgreedOnDevice: true, on: self)
    }

    func groupDeleteAsAgreed(_ params: GroupDeleteParams, origin: String) async -> GroupDeleteDone {
        await removals.groupDelete(params, origin: origin, isAgreedOnDevice: true, on: self)
    }

    func deleteFacts(of found: WorkspaceAddresses.Found, unsentNotes: Int) async throws(HostError)
        -> WorkspaceDeleteFactsAnswer
    {
        try await deviceDeletes.facts(of: found, unsentNotes: unsentNotes, on: self)
    }

    func delete(
        _ found: WorkspaceAddresses.Found,
        agreed: WorkspaceDeleteAgreement,
        unsentNotes: Int,
        origin: String
    ) async throws(HostError) -> WorkspaceDeleteAnswer {
        try await deviceDeletes.delete(found, agreed: agreed, unsentNotes: unsentNotes, origin: origin, on: self)
    }

    func undoDelete(_ id: UUID) async throws(HostError) -> WorkspaceUndoAnswer {
        try await deviceDeletes.undo(id, on: self)
    }
}

extension DeviceDeletesEngine {
    fileprivate func agents(in folders: Set<String>) -> [(id: String, isBusy: Bool)] {
        agentsInPanes.compactMap { record in
            guard let id = record.agentID, let place = record.workspace,
                folders.contains(PathKey.normalized(place.folder)), let turn = turnEntry(of: id)?.turn,
                turn.exit == nil
            else { return nil }
            return (id, turn.displayStatus.isBusy)
        }
    }
}

extension WorkspaceDeleteFacts {
    /// What there is to stop or lose since `shown` that the snapshots of the worktrees do not tell.
    fileprivate func change(since shown: WorkspaceDeleteFacts) -> String? {
        let known = Set(shown.agents.filter(\.isBusy).map(\.agentID))
        if agents.contains(where: { $0.isBusy && !known.contains($0.agentID) }) { return DeleteWords.agentWorksNow }
        return unsentNotes > shown.unsentNotes ? DeleteWords.newNotes : nil
    }
}

extension WorkspaceDeleteFacts.Repository {
    fileprivate init(name: String, _ snapshot: RemovalSnapshot, target: String, unmergedCommits: Int) {
        let removed = snapshot.targetMember
        self.init(
            name: name,
            branch: removed?.branch,
            target: target,
            isMerged: removed?.mergedIntoBase == true || snapshot.squashedAtTip,
            uncommittedFiles: snapshot.members.reduce(0) { $0 + $1.uncommitted.count },
            unmergedCommits: unmergedCommits
        )
    }
}

extension BusyReason {
    fileprivate var program: String? {
        switch self {
        case .process(_, let name): name
        case .agentLock(let agent, alive: true): agent.displayName
        case .foreignLock(let reason): reason
        case .agentLock(_, alive: false), .drakkarTab, .setup, .leftBehind, .unchecked: nil
        }
    }
}

extension GroupRemoval {
    fileprivate var leftover: String? {
        switch folder {
        case .notUnlinked(let reason), .failed(let reason): reason
        case .emptied(gone: false):
            keptFiles.isEmpty ? "Its folder stays." : "Its folder stays with \(keptFiles.joined(separator: ", "))."
        case .kept, .root, .emptied(gone: true): nil
        }
    }
}

extension RemovalResult {
    fileprivate var branchThatStayed: String? {
        steps.lazy.compactMap { done in
            if case (.keepBranch(let branch, _), .keptBranch) = (done.step, done.outcome) { branch } else { nil }
        }.first
    }

    fileprivate var branchFailure: String? {
        steps.lazy.compactMap { done in
            guard case (.deleteBranch(let branch, _), .failed(let reason)) = (done.step, done.outcome) else {
                return nil
            }
            return "\(branch) not deleted: \(reason)"
        }.first
    }
}
