import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the engine keeps for the work of the workspaces its agents created, besides ``WorkspaceWork``.
struct WorkspaceWorkWaits {
    /// The end of turn of an agent that waits for reports.
    struct ReportWait {
        let id: UUID
        let delivery: ReportDelivery
    }

    /// The end of turn of each agent waiting for reports, by pane.
    var reports: [String: ReportWait] = [:]
    /// The setup of each workspace a client prepares, by the key of its folder (`agent.childSetup`).
    var setups: [String: ChildSetupState] = [:]
    /// When a client last told the setup of each folder, any: its agent's start is the client's from then on.
    ///
    /// What it told before a creation of the engine started making the folder is of a workspace there before.
    var toldSetups: [String: ContinuousClock.Instant] = [:]
    /// The last count of the workspaces that hold their agents.
    var count = WorkspaceWork.Count()
    /// True while a count is queued.
    var countQueued = false
    /// The projects whose lists the engine follows for its counts, by key.
    var followed: [String: URL] = [:]
    /// The panes whose agent answers a prompt the reports of its workspaces woke it with: the end of that turn is no
    /// news of its own.
    var wokenByReports: Set<String> = []
    /// The panes whose agent answers the user's prompt while its workspaces held it: the end of that turn is news.
    var answeringUser: Set<String> = []
    /// How long an agent sent the reports of its workspaces has to wake with them, in place of its own wake grace.
    var reportWakeGrace: Duration?
}

/// The work of the workspaces a machine's agents created.
///
/// The engine counts the workspaces that hold their agent, tells each count that changed a turn on the `agents` topic
/// as a fact (`children`), makes their reports, answers the agents' waits for them (`/reports`) and tells a starting
/// session what it missed, with or without a client.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EngineWork {
    /// What holds each agent, and the reports of the workspaces it created.
    private(set) var kept = WorkspaceWork()
    private(set) var waits = WorkspaceWorkWaits()
    private(set) var mail = AgentMail()

    /// The connection the engine follows its own lists as.
    static let workOrigin = "host:work"

    /// Keeps whose turn the agent in the pane `agentID` answers before its turn takes `event`, its own: a prompt the
    /// reports of its workspaces woke it with, or the user's while they held it, which `hold` tells.
    func followAnswer(_ event: AgentEvent, of agentID: String, hold: AgentHold) {
        if event.endsSession || event.isUserPrompt {
            if event.isUserPrompt, hold.workspaces > 0 {
                waits.answeringUser.insert(agentID)
            } else {
                waits.answeringUser.remove(agentID)
            }
        }
        guard event.isPrompt else { return }
        if event.isUserPrompt {
            waits.wokenByReports.remove(agentID)
        } else if hold.wakesWithReports {
            waits.wokenByReports.insert(agentID)
        }
    }

    func answerMarks(of agentID: String) -> AgentNotices.Marks {
        AgentNotices.Marks(
            answersUser: waits.answeringUser.contains(agentID),
            wokenByReports: waits.wokenByReports.contains(agentID)
        )
    }

    func keepAnswerMarks(_ marks: AgentNotices.Marks, of agentID: String) {
        if !marks.answersUser { waits.answeringUser.remove(agentID) }
        if !marks.wokenByReports { waits.wokenByReports.remove(agentID) }
    }

    func setReportWakeGrace(_ grace: Duration?) {
        waits.reportWakeGrace = grace
    }

    func forgetAnswerMarks(of agentID: String) {
        waits.wokenByReports.remove(agentID)
        waits.answeringUser.remove(agentID)
    }

    /// Takes each change of the work of the workspaces the clients `told`, and counts again after each start or end of
    /// a creation (`creations`): a workspace a creation makes may hold its agent before its list has it.
    static func follow(told: AsyncStream<ToldWork>, creations: AsyncStream<Void>, for engine: some WorkEngine) {
        engine.background.follow { [weak engine] in
            for await told in told {
                guard let engine else {
                    told.queued()
                    continue
                }
                engine.queueWork(told)
            }
        }
        engine.background.follow { [weak engine] in
            for await _ in creations {
                await engine?.isolated { $0.work.scheduleCount(on: $0) }
            }
        }
    }

    func takeWork(_ change: ToldWork.Change, on engine: isolated some WorkEngine) {
        switch change {
        case .setup(let workspace, let setup):
            let folder = PathKey.normalized(workspace)
            waits.setups[folder] = setup
            // Ready, told of a workspace gone already: another made in its folder later has not started its agent.
            let known =
                waits.count.children.contains { $0.child.folder == folder }
                || engine.editScopes.creationsMade()[folder] != nil
            if setup != nil || known { waits.toldSetups[folder] = .now }
        case .placed:
            break
        }
        scheduleCount(on: engine)
    }

    /// Forgets what the clients told of the setup of the workspace at `folder`, which its project's list no longer has:
    /// another made in its folder later starts afresh.
    func forgetSetup(of folder: URL) {
        forgetSetup(ofKey: PathKey.normalized(folder))
    }

    /// Forgets what the clients told of the setup of the workspace whose folder has the key `folder`.
    private func forgetSetup(ofKey folder: String) {
        waits.setups[folder] = nil
        waits.toldSetups[folder] = nil
    }

    /// What the clients told of the setup of the folder whose key is `folder`, if anything; `nil` setup for ready.
    ///
    /// What they told before `creation` started making the folder counts as untold.
    private func toldSetup(
        of folder: String,
        since creation: EditScopes.Creation?
    ) -> (told: Bool, setup: ChildSetupState?) {
        guard let at = waits.toldSetups[folder], creation.map({ at >= $0.startedAt }) ?? true else {
            return (false, nil)
        }
        return (true, waits.setups[folder])
    }

    /// Queues one count of the workspaces that hold their agents after the hooks read before it, unless one is queued.
    func scheduleCount(on engine: isolated some WorkEngine) {
        guard !waits.countQueued else { return }
        waits.countQueued = true
        _ = engine.hookOrder.enqueue { await engine.isolated { await $0.work.countWork(on: $0) } }
    }

    /// Counts the work again after what was queued before, and returns once that count ran.
    func countWorkNow(on engine: isolated some WorkEngine) async {
        scheduleCount(on: engine)
        await engine.waitForQueued()
    }

    /// Counts the workspaces that hold each agent, makes the reports of those whose work ended, answers the waits they
    /// decide, and gives each agent its count; a count that changed a turn calls for another.
    func countWork(on engine: isolated some WorkEngine) async {
        waits.countQueued = false
        let children = await gatherChildren(on: engine)
        let open = engine.openTurns
        let kinds = engine.turnEntries.mapValues(\.kind)
        let count = WorkspaceWork.count(children, turns: open, kinds: kinds)
        // A busy child this count misses is read afresh from its folder: one read of its project's list may miss it,
        // and only one gone from disk is let go of with its work.
        let missed = kept.missed(by: count)
        let stillThere = missed.filter { Self.holdsWorkspace(atFolder: $0.value, log: engine.log) }
        let deleted = missed.filter { !FileManager.default.fileExists(atPath: $0.value) }
        let failed = kept.takeReports(
            of: count,
            turns: engine.turnEntries.mapValues(\.turn),
            kinds: kinds,
            now: engine.turnNow(),
            stillThere: Set(stillThere.keys),
            deleted: Set(deleted.keys)
        )
        waits.count = count
        mail.follow(children, deleted: Set(deleted.keys))
        servePost(on: engine)
        // A change of a turn counts again: a release changes whether its agent holds the agent that created its own
        // workspace.
        for agentID in engine.turnEntries.keys.sorted() {
            var holds = count.agents[agentID] ?? .none
            holds.failed.formUnion(failed)
            engine.takeFound(.children(holds), of: agentID)
        }
    }

    /// True while the folder `folder` holds a workspace: a linked worktree whose gitdir has Drakkar's marker, read now.
    ///
    /// The folder of a workspace of several repositories is no worktree, so it never holds one here: such a child comes
    /// from its group's record, not from a read of a list that can miss it.
    static func holdsWorkspace(atFolder folder: String, log: DrakkarLog) -> Bool {
        guard let gitdir = AgentFilesSync.linkedGitdir(of: URL(filePath: folder, directoryHint: .isDirectory)) else {
            return false
        }
        return WorktreeMarkers.read(gitdir: gitdir, log: log) != nil
    }

    /// The workspaces agents created in the projects the machine's agents are placed in, as the engine's lists have
    /// them, with the setup a client prepares and the agents placed in each.
    private func gatherChildren(on engine: isolated some WorkEngine) async -> [WorkspaceWork.Child] {
        let placed = engine.places.all()
        var projects: [String: URL] = [:]
        for workspace in placed.values {
            let project = URL(filePath: workspace.project, directoryHint: .isDirectory)
            projects[PathKey.normalized(project)] = project
        }
        await follow(projects, on: engine)
        var byFolder: [String: [String]] = [:]
        for (agentID, workspace) in placed where engine.turnEntry(of: agentID)?.isAgentPane == true {
            byFolder[PathKey.normalized(workspace.folder), default: []]
                .append(agentID)
        }
        let made = engine.editScopes.creationsMade()
        let groups = await engine.editScopes.groups()
        var children: [WorkspaceWork.Child] = []
        for (root, project) in projects.sorted(by: { $0.key < $1.key }) {
            let creations = made.filter { PathKey.normalized($0.value.project) == root }
            children += await gatherChildren(
                of: project,
                root: root,
                creations: creations.filter { !$0.value.isGroup },
                agents: byFolder,
                on: engine
            )
            let own = groups.filter { $0.createdBy == .agent && PathKey.normalized($0.root) == root }
            children += await gatherChildren(
                of: own,
                root: root,
                creations: creations.filter(\.value.isGroup),
                agents: byFolder,
                on: engine
            )
        }
        // No agent counts on the ended creations of other projects.
        for (folder, creation) in made where projects[PathKey.normalized(creation.project)] == nil {
            engine.editScopes.forgetCreation(folder)
        }
        return children
    }

    /// The workspaces agents created in `project`, whose key is `root`: those its list has, and those `creations`, the
    /// engine's creations there, are making, with the agents placed in each folder by its key.
    private func gatherChildren(
        of project: URL,
        root: String,
        creations: [String: EditScopes.Creation],
        agents: [String: [String]],
        on engine: isolated some WorkEngine
    ) async -> [WorkspaceWork.Child] {
        let (lists, editScopes) = (engine.lists, engine.editScopes)
        var entries = await lists.current(of: project)?.entries ?? []
        // A creation that just ended made a workspace its list may not have yet, or not with its marker: read again.
        if creations.contains(where: { folder, creation in
            creation.isOver && !entries.contains { PathKey.normalized($0.worktree.path) == folder && $0.marker != nil }
        }) {
            entries = (try? await lists.list(project, origin: Self.workOrigin))?.entries ?? entries
        }
        let names = await editScopes.names(of: project)
        let awaiting = awaitingStart(creations, in: entries, agents: agents, on: engine)
        var children: [WorkspaceWork.Child] = []
        var listed: Set<String> = []
        for entry in entries where entry.kind == .workspace || entry.kind == .inRepositoryWorkspace {
            let path = entry.worktree.path
            let folder = PathKey.normalized(path)
            // Listed before its marker is written, it is still the creation's.
            guard let marker = entry.marker else { continue }
            listed.insert(folder)
            // A project of a workspace of several repositories counts with its workspace, not on its own.
            guard marker.createdBy == .agent, marker.groupID == nil else { continue }
            let setup = toldSetup(of: folder, since: creations[folder]).setup
            var failure: String?
            if case .failed(let output) = setup { failure = output }
            // A creation that ends after `creations` was read is still under way in this count, else neither it nor
            // `awaiting` would hold the agent, and the child's report would say its agent stopped; its end counts again.
            let creating = editScopes.isCreating(path) || creations[folder].map { !$0.isOver } == true
            children.append(
                WorkspaceWork.Child(
                    key: "\(root)/\(path.lastPathComponent)",
                    folder: folder,
                    name: EditScopeFacts.toolName(of: EditScopeFacts.copy(of: entry), names: names),
                    requester: marker.requester,
                    isPreparing: setup == .preparing || creating || awaiting.contains(folder)
                        || waitsForSetupAnswer(folder, on: engine),
                    setupFailure: failure,
                    agents: (agents[folder] ?? []).sorted()
                )
            )
        }
        for (folder, creation) in creations.sorted(by: { $0.key < $1.key }) where !creation.isOver {
            // Made just now, and not in the list read before: it holds its agent from the answer that told it so.
            guard creation.createdBy == .agent, !listed.contains(folder) else { continue }
            let copy = EditScopeFacts.Copy(
                path: creation.folder,
                kind: .workspace,
                branch: creation.branch,
                folderName: creation.folder.lastPathComponent,
                groupID: nil
            )
            children.append(
                WorkspaceWork.Child(
                    key: "\(root)/\(creation.folder.lastPathComponent)",
                    folder: folder,
                    name: EditScopeFacts.toolName(of: copy, names: names),
                    requester: creation.requester,
                    isPreparing: true,
                    setupFailure: nil,
                    agents: (agents[folder] ?? []).sorted()
                )
            )
        }
        return children
    }

    /// The folders of the workspaces among `creations` whose creation is over but whose agent did not start yet.
    ///
    /// Such a workspace is in the list `entries`, no client told its setup and no agent is placed in it by `agents`,
    /// while the agent that asked for it is open. It is still made ready: a child gone idle at once would report its
    /// agent stopped. The creations of the others are forgotten.
    private func awaitingStart(
        _ creations: [String: EditScopes.Creation],
        in entries: [ClassifiedWorktree],
        agents: [String: [String]],
        on engine: isolated some WorkEngine
    ) -> Set<String> {
        var awaiting: Set<String> = []
        for (folder, creation) in creations where creation.isOver {
            let listed = entries.contains { PathKey.normalized($0.worktree.path) == folder && $0.marker != nil }
            let asker = creation.requester.holder(among: engine.openTurns.openAgents)
            if creation.createdBy == .agent, listed, asker != nil, !toldSetup(of: folder, since: creation).told,
                (agents[folder] ?? []).isEmpty
            {
                awaiting.insert(folder)
            } else {
                engine.editScopes.forgetCreation(folder)
            }
        }
        return awaiting
    }

    /// The workspaces of several repositories in `groups`, which agents created in the folder whose key is `root`, and
    /// those `creations`, the engine's creations there, made before a client put them among the groups, with the agents
    /// placed in each folder by its key: the agent that asked for one is in its projects' markers, or its creation.
    private func gatherChildren(
        of groups: [WorkspaceGroup],
        root: String,
        creations: [String: EditScopes.Creation],
        agents: [String: [String]],
        on engine: isolated some WorkEngine
    ) async -> [WorkspaceWork.Child] {
        guard !groups.isEmpty || !creations.isEmpty else { return [] }
        let (lists, editScopes) = (engine.lists, engine.editScopes)
        let names = await editScopes.names(of: URL(filePath: root, directoryHint: .isDirectory))
        var children: [WorkspaceWork.Child] = []
        var kept: Set<String> = []
        for group in groups {
            var marker: DrakkarWorktreeMarker?
            for member in group.members where marker == nil {
                let worktree = PathKey.normalized(member.worktree)
                let entries = await lists.current(of: member.project)?.entries ?? []
                marker = entries.first { PathKey.normalized($0.worktree.path) == worktree }?.marker
            }
            let folder = PathKey.normalized(group.folder)
            kept.insert(folder)
            let setup = toldSetup(of: folder, since: creations[folder]).setup
            var failure: String?
            if case .failed(let output) = setup { failure = output }
            // As for a single workspace, a creation that ends after `creations` was read is still under way here.
            let creating =
                editScopes.isCreating(group.folder) || group.members.contains { editScopes.isCreating($0.worktree) }
                || creations[folder].map { !$0.isOver } == true
            children.append(
                WorkspaceWork.Child(
                    key: "\(root)/\(group.folder.lastPathComponent)",
                    folder: folder,
                    name: EditScopeFacts.toolName(of: group, names: names),
                    requester: marker?.requester ?? creations[folder]?.requester ?? AgentRequester(),
                    isPreparing: setup == .preparing || creating
                        || awaitsStart(folder, creations[folder], agents, on: engine)
                        || waitsForSetupAnswer(folder, on: engine),
                    setupFailure: failure,
                    agents: (agents[folder] ?? []).sorted()
                )
            )
        }
        for (folder, creation) in creations.sorted(by: { $0.key < $1.key }) where !kept.contains(folder) {
            // Made, or being made, before a client put it among the groups: it holds its agent from the answer that
            // told it so.
            guard creation.createdBy == .agent else {
                // One the user made holds nobody, and is forgotten once over.
                editScopes.forgetCreation(folder)
                continue
            }
            guard !creation.isOver || awaitsStart(folder, creation, agents, on: engine) else { continue }
            let copy = EditScopeFacts.Copy(
                path: creation.folder,
                kind: .workspace,
                branch: nil,
                folderName: creation.folder.lastPathComponent,
                groupID: nil
            )
            children.append(
                WorkspaceWork.Child(
                    key: "\(root)/\(creation.folder.lastPathComponent)",
                    folder: folder,
                    name: EditScopeFacts.toolName(of: copy, names: names),
                    requester: creation.requester,
                    isPreparing: true,
                    setupFailure: nil,
                    agents: (agents[folder] ?? []).sorted()
                )
            )
        }
        return children
    }

    /// True while the workspace whose folder has the key `folder` waits for the user's "Run this setup?" before the
    /// engine starts its agent: kept with the waits, so it holds its creator after the daemon restarted too.
    private func waitsForSetupAnswer(_ folder: String, on engine: isolated some WorkEngine) -> Bool {
        engine.waitingStarts.values.contains { PathKey.normalized($0.start.workspace.path) == folder }
    }

    /// Whether the workspace of several repositories at the folder `folder` that `creation` made awaits its agent.
    ///
    /// It does while no client told its setup and no agent is placed in it by `agents`, and the agent that asked for
    /// it is open: a group gone idle at once would report its agent stopped. Once it no longer awaits, its creation is
    /// forgotten.
    private func awaitsStart(
        _ folder: String,
        _ creation: EditScopes.Creation?,
        _ agents: [String: [String]],
        on engine: isolated some WorkEngine
    ) -> Bool {
        guard let creation, creation.isOver else { return false }
        let asker = creation.requester.holder(among: engine.openTurns.openAgents)
        if creation.createdBy == .agent, asker != nil, !toldSetup(of: folder, since: creation).told,
            (agents[folder] ?? []).isEmpty
        {
            return true
        }
        engine.editScopes.forgetCreation(folder)
        return false
    }

    /// Follows the lists of `projects` and lets go of those no agent is placed in any more: a followed list is read
    /// again only when the project's worktrees change.
    private func follow(_ projects: [String: URL], on engine: isolated some WorkEngine) async {
        let lists = engine.lists
        for (key, project) in projects where waits.followed[key] == nil {
            // A project no client laid out has no list: its agents' children hold nobody until one does.
            guard (try? await lists.list(project, origin: Self.workOrigin)) != nil else { continue }
            waits.followed[key] = project
        }
        for (key, project) in waits.followed where projects[key] == nil {
            await lists.unfollow(project, origin: Self.workOrigin)
            waits.followed[key] = nil
        }
    }
}

extension EngineWork {
    // MARK: - Waits for reports

    /// Waits for reports of the workspaces the agent in the pane `agentID` created, for its end of turn, after the
    /// hooks read before.
    ///
    /// Answers at once with the reports and messages not given to it yet, or with nothing when it has no workspace and
    /// no open agent created its own; else once one is in, none can come, its next turn starts or its pane closes. A
    /// new wait of the same agent ends the one before with nothing; so does the cancellation of the caller, and an
    /// answer it can no longer take is settled as never sent.
    ///
    /// - Returns: The answer that wakes the agent, which the caller settles once it is written or never is; `nil` for
    ///   none.
    static func waitForReports(ofAgent agentID: String, from engine: some WorkEngine) async -> WorkspaceReportsAnswer? {
        let id = UUID()
        let delivery = ReportDelivery { [weak engine] in
            // swiftlint:disable:next unowned_task - a hop into the actor
            Task { await engine?.isolated { $0.work.endReportWait(of: agentID, id: id, on: $0) } }
        }
        _ = engine.hookOrder.enqueue {
            await engine.isolated { $0.work.openReportWait(of: agentID, id: id, delivery, on: $0) }
        }
        let answer = await delivery.take()
        guard Task.isCancelled, let answer else { return answer }
        answer.settle(false)
        return nil
    }

    /// The reports of the workspaces the agent of a `/reports` request created as the hook's answer: its text once
    /// they are in, empty when there are none, or once `limit` passed; the answer carries their settling,
    /// for the hook server once it wrote them or could not.
    static func reportsAnswer(
        to request: HookRequest,
        within limit: Duration,
        from engine: some WorkEngine
    ) async -> HookAnswer {
        let answer = await HookWaits.reports(of: request.agentID, within: limit) {
            await waitForReports(ofAgent: $0, from: engine)
        }
        return HookAnswer(answer)
    }

    /// Opens the wait `id` of the agent `agentID` for reports, which `delivery` answers.
    private func openReportWait(
        of agentID: String,
        id: UUID,
        _ delivery: ReportDelivery,
        on engine: isolated some WorkEngine
    ) {
        endReportWait(of: agentID, on: engine)
        guard !delivery.isDropped, engine.openTurns[agentID] != nil else {
            delivery.give(nil)
            return
        }
        waits.reports[agentID] = WorkspaceWorkWaits.ReportWait(id: id, delivery: delivery)
        if sendPost(to: agentID, on: engine) { return }
        // A workspace the user continues later holds the agent again: its report still wakes it.
        guard awaitsPost(agentID) else {
            waits.reports[agentID] = nil
            engine.takeFound(.reportWakeClosed, of: agentID)
            delivery.give(nil)
            return
        }
        engine.takeFound(.reportWaitOpened, of: agentID)
    }

    /// Ends the wait of the agent `agentID` with nothing; with `id`, only that wait.
    func endReportWait(of agentID: String, id: UUID? = nil, on engine: isolated some WorkEngine) {
        guard let wait = waits.reports[agentID], id == nil || wait.id == id else { return }
        waits.reports[agentID] = nil
        // Its workspaces still hold it, as when the hook's time is up: it waits until they let it go, and that
        // release ends its turn.
        engine.takeFound(.reportWaitEnded, of: agentID)
        wait.delivery.give(nil)
    }

    func servePost(on engine: isolated some WorkEngine) {
        let open = engine.openTurns
        for agentID in waits.reports.keys where open[agentID] == nil { endReportWait(of: agentID, on: engine) }
        for agentID in open.keys.sorted() where !sendPost(to: agentID, on: engine) {
            if waits.reports[agentID] != nil, !awaitsPost(agentID) { endReportWait(of: agentID, on: engine) }
        }
    }

    /// True while reports or messages may come to the agent `agentID`: it created workspaces, or the agent that
    /// created its own is open.
    private func awaitsPost(_ agentID: String) -> Bool {
        waits.count.agents[agentID] != nil || waits.count.helpers.contains(agentID)
    }

    /// Hands the agent `agentID` the reports and the messages still pending for it, through its adapter's courier,
    /// which wakes it with them: until the wake turns it working, its workspaces' release does not make it done.
    ///
    /// - Returns: False when nothing is pending, or its agent takes nothing now.
    @discardableResult
    func sendPost(to agentID: String, on engine: isolated some WorkEngine) -> Bool {
        guard kept.hasPending || !mail.letters.isEmpty, let courier = courier(to: agentID, on: engine) else {
            return false
        }
        let agent = engine.followedAgent(of: agentID)
        let keys = kept.pending(for: agentID, among: engine.openTurns, waking: agent)
        let letters = mail.pending(for: agentID, among: engine.openTurns.openAgents)
        guard let text = text(of: letters, keys, to: agentID, on: engine) else { return false }
        waits.reports[agentID] = nil
        let id = UUID()
        kept.mark(keys, .sending(id: id))
        mail.send(Set(letters.map(\.id)), in: id)
        engine.takeFound(keys.isEmpty ? .messagesSent(id) : .reportsSent(id), of: agentID)
        engine.background.follow { [weak engine] in
            let sent = await courier(text)
            await engine?.isolated { $0.work.settlePost(id, sent: sent, of: agentID, on: $0) }
        }
        return true
    }

    private func courier(to agentID: String, on engine: isolated some WorkEngine) -> AgentCourier? {
        guard let turn = engine.openTurns[agentID], turn.exit == nil else { return nil }
        let wait = waits.reports[agentID]?.delivery
        guard wait != nil || turn.hold.wakeOpen else { return nil }
        var endOfTurn: AgentCourier?
        if let wait { endOfTurn = { text in await wait.give(text) } }
        let recipient = AgentRecipient(
            seat: AgentSeat(pane: agentID, session: turn.sessionID),
            endOfTurn: endOfTurn
        )
        return engine.adapters[engine.followedAgent(of: agentID)]?.courier(to: recipient)
    }

    private func text(
        of letters: [AgentMail.Letter],
        _ keys: [String],
        to agentID: String,
        on engine: isolated some WorkEngine
    ) -> String? {
        var parts = letters.map { letter in
            letter.message.message(
                replyWay: replyWay(to: [letter.writerPane], in: letter.writerWorkspaceName, from: agentID, on: engine)
            )
        }
        var replyWays: [String: AgentReplyWay] = [:]
        for state in waits.count.children where keys.contains(state.child.key) {
            let child = state.child
            replyWays[child.key] = replyWay(to: child.agents, in: child.name, from: agentID, on: engine)
        }
        if let reports = kept.message(keys, replyWays: replyWays, now: engine.turnNow()) { parts.append(reports) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// How the agent `reader` answers the agents `agentIDs` of `workspace`: with their own message tool when they share
    /// one, which reaches a busy agent too; `nil` when none of them is open.
    private func replyWay(
        to agentIDs: [String],
        in workspace: String,
        from reader: String,
        on engine: isolated some WorkEngine
    ) -> AgentReplyWay? {
        if let address = engine.sessionAddress(among: agentIDs, from: reader) { return .session(address) }
        let kind = engine.followedAgent(of: reader)
        let hasOwnTool = engine.adapters[kind]?.agent.sessionMessageTool != nil
        let open = engine.openTurns
        let needsOurs = agentIDs.contains { agentID in
            guard let turn = open[agentID], turn.exit == nil else { return false }
            return !hasOwnTool || engine.followedAgent(of: agentID) != kind
        }
        return needsOurs ? .workspace(workspace) : nil
    }

    func send(
        _ text: String,
        to reader: MessageReader,
        from sender: String,
        in workspace: String,
        on engine: isolated some WorkEngine
    ) -> WorkspaceMessageAnswer {
        guard let child = waits.count.children.first(where: { $0.child.folder == reader.workspace })?.child else {
            return .notYours
        }
        let open = engine.openTurns
        let from: WorkspaceMessage.Sender
        let readerPane: String?
        switch reader {
        case .creator:
            guard child.agents.contains(sender) else { return .notYours }
            from = .workspace(child.name)
            readerPane = child.requester.holder(among: open.openAgents)
        case .agent:
            guard child.requester.holder(among: open.openAgents) == sender else { return .notYours }
            guard !child.isPreparing else { return .gettingReady }
            from = .creator
            readerPane = child.agents.filter { open[$0].map { $0.exit == nil } == true }
                .max { (open[$0]?.lastTurnEnd?.date ?? .distantPast) < (open[$1]?.lastTurnEnd?.date ?? .distantPast) }
        }
        guard let readerPane, let turn = open[readerPane], turn.exit == nil else { return .noAgent }
        let seat = AgentRequester(pane: readerPane, session: turn.sessionID)
        let letter = AgentMail.Letter(
            message: WorkspaceMessage(from: from, text: text),
            childKey: child.key,
            reader: from == .creator ? seat : child.requester,
            writerPane: sender,
            writerWorkspaceName: workspace
        )
        guard mail.take(letter) else { return .tooMany }
        if sendPost(to: readerPane, on: engine) { return .onItsWay }
        return turn.ownStatus.isBusy || turn.hold.canWake ? .atTurnEnd : .atNextTurn
    }

    /// Settles the answer `id` to the agent `agentID`: its reports and messages are given once it went out, and pending
    /// again when it did not.
    ///
    /// Pending ones wait for the agent's next end of turn or session start. The agent sent its reports waits for the
    /// wake for its grace; one it never got, or a wake that does not come, leaves it to its workspaces' release.
    private func settlePost(_ id: UUID, sent: Bool, of agentID: String, on engine: isolated some WorkEngine) {
        kept.settle(id, sent: sent)
        mail.settle(id, sent: sent)
        guard sent else {
            engine.queueTake(.reportWakeLapsed(id), of: agentID)
            return
        }
        let grace = waits.reportWakeGrace ?? engine.wakeGrace(of: engine.followedAgent(of: agentID))
        engine.background.follow { [weak engine] in
            guard (try? await Task.sleep(for: grace)) != nil else { return }
            engine?.queueTake(.reportWakeLapsed(id), of: agentID)
        }
    }

    /// The last report of the workspace at `path`, `nil` before its work first ended or paused; shown to the agent
    /// `caller`, it counts as given when that agent created the workspace.
    func readReport(ofWorkspace path: String, by caller: String, on engine: isolated some WorkEngine)
        -> WorkspaceReport?
    {
        let folder = PathKey.normalized(path)
        guard let key = waits.count.children.first(where: { $0.child.folder == folder })?.child.key,
            let entry = kept.reports[key]
        else { return nil }
        if entry.delivery == .pending, entry.requester.holder(among: engine.openTurns.openAgents) == caller {
            kept.mark([key], .delivered)
        }
        return entry.report
    }

    func creator(ofWorkspace folder: String, on engine: isolated some WorkEngine) -> String? {
        waits.count.children.first { $0.child.folder == folder }?.child.requester
            .holder(among: engine.openTurns.openAgents)
    }

    /// Answers `agent.report` on the engine, whose count knows the workspace's report.
    func answerReport(
        _ id: RequestID,
        _ message: [UInt8],
        on connection: FrameConnection,
        of engine: isolated some WorkEngine
    ) {
        do throws(RPCErrorObject) {
            let params = try RPCCoding.decode(RPCRequest<AgentReportParams>.self, from: message).params
            engine.reply(
                id,
                AgentReportReply(report: readReport(ofWorkspace: params.workspace, by: params.agentID, on: engine)),
                on: connection
            )
        } catch {
            engine.send(RPCFailure(id: id, error: error), on: connection)
        }
    }

    // MARK: - Lists

    /// How far the work of each workspace an agent created in `project` is, as the last count found it: what a
    /// `workspace.list` of the project tells.
    func status(ofProject project: URL) -> [WorkspaceWorkStatus] {
        let root = PathKey.normalized(project)
        let count = waits.count
        let holders = count.agents.sorted { $0.key < $1.key }
        return count.children.filter { PathKey.isStrictlyInside($0.child.key, root) }.map { state in
            let child = state.child
            let phase: WorkspaceWorkStatus.Phase =
                if child.setupFailed {
                    .setupFailed
                } else if child.isPreparing {
                    .preparing
                } else {
                    state.isBusy ? .working : .idle
                }
            return WorkspaceWorkStatus(
                workspace: URL(filePath: child.folder, directoryHint: .isDirectory),
                phase: phase,
                holding: holders.first { $0.value.holding.contains(child.key) }?.key,
                report: kept.reports[child.key]?.report.outcome
            )
        }
    }

    // MARK: - Session start

    /// The context a session of the pane `agentID` starting for `reason` on `session` gets: the projects of its
    /// workspace of a folder of several repositories, the Always rules of its project's flow, and, resumed, cleared or
    /// compacted, the reports of the workspaces it created and the messages that it has not had yet, which count as
    /// given.
    ///
    /// - Returns: `nil` when there is nothing to add.
    func sessionStartContext(
        ofAgent agentID: String,
        agent: AgentKind,
        session: String,
        reason: SessionStartReason?,
        on engine: isolated some WorkEngine
    ) async -> String? {
        guard let place = engine.places.workspace(of: agentID) else { return nil }
        let project = URL(filePath: place.project, directoryHint: .isDirectory)
        let group = await groupContext(of: place, on: engine)
        let rules = await engine.flowRules(ofProject: project, agent: agent)
        var post: String?
        if let reason, reason.agentGoesOn {
            let keys = kept.pending(for: agentID, among: engine.openTurns, startingOn: session)
            let letters = mail.pending(for: agentID, among: engine.openTurns.openAgents(agentID, on: session))
            kept.mark(keys, .delivered)
            mail.drop(Set(letters.map(\.id)))
            post = text(of: letters, keys, to: agentID, on: engine)
        }
        let parts = [group, rules, post].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// The agent's output that adds context to the session that the hook just read starts, in its turn: what it missed
    /// counts as given then (``sessionStartContext(ofAgent:agent:session:reason:on:)``); `nil` for any other hook.
    func startContext(
        of receipt: HookReceipt,
        _ request: HookRequest,
        on engine: isolated some WorkEngine
    ) async -> [UInt8]? {
        guard receipt.reply == .context, let agentID = request.agentID,
            let event = receipt.events.first(where: { $0.contextMoment == .sessionStart }),
            case .sessionStarted(let reason, _) = event.kind,
            let context = await sessionStartContext(
                ofAgent: agentID,
                agent: request.agent,
                session: event.sessionID,
                reason: reason,
                on: engine
            )
        else { return nil }
        return engine.adapters[request.agent]?.hookReader.contextOutput(context, at: .sessionStart)
    }

    /// The projects of the workspace of a folder of several repositories `place` is, `nil` for any other place.
    private func groupContext(of place: AgentWorkspace, on engine: isolated some WorkEngine) async -> String? {
        let editScopes = engine.editScopes
        let folder = PathKey.normalized(place.folder)
        let groups = await editScopes.groups()
        guard let group = groups.first(where: { PathKey.normalized($0.folder) == folder }) else { return nil }
        let title = EditScopeFacts.toolName(of: group, names: await editScopes.names(of: group.root))
        let leftOut = NestedRepositories.firstLevel(in: group.root)
            .filter { group.member(of: $0) == nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return group.sessionContext(title: title, leftOut: leftOut)
    }
}

enum MessageReader {
    case creator(ofWorkspace: String)
    case agent(ofWorkspace: String)

    var workspace: String {
        switch self {
        case .creator(let key), .agent(let key): key
        }
    }
}

/// The one answer of an agent's wait for reports, from the engine that gives it to the caller that takes it: an answer
/// given once the caller is gone is settled as never sent, so its reports stay pending.
final class ReportDelivery: Sendable {
    private enum Phase {
        case open
        case taking(CheckedContinuation<WorkspaceReportsAnswer?, Never>)
        case given(WorkspaceReportsAnswer?)
        case closed
    }

    private let phase = Mutex(Phase.open)
    private let dropped = Mutex(false)
    private let onDrop: @Sendable () -> Void

    /// - Parameter onDrop: Called once the caller is gone before an answer.
    init(onDrop: @escaping @Sendable () -> Void) {
        self.onDrop = onDrop
    }

    /// True once the caller is gone.
    var isDropped: Bool { dropped.withLock { $0 } }

    func give(_ text: String) async -> Bool {
        let (settled, settle) = AsyncStream.makeStream(of: Bool.self)
        give(
            WorkspaceReportsAnswer(text: text) { sent in
                settle.yield(sent)
                settle.finish()
            }
        )
        return await settled.first { _ in true } ?? false
    }

    /// Gives the answer, once; one that nobody takes any more is settled as never sent.
    func give(_ answer: WorkspaceReportsAnswer?) {
        let (taker, lost): (CheckedContinuation<WorkspaceReportsAnswer?, Never>?, WorkspaceReportsAnswer?) =
            phase.withLock { phase in
                switch phase {
                case .open:
                    phase = .given(answer)
                    return (nil, nil)
                case .taking(let taker):
                    phase = .closed
                    return (taker, nil)
                case .given, .closed:
                    return (nil, answer)
                }
            }
        taker?.resume(returning: answer)
        lost?.settle(false)
    }

    /// Waits for the answer; cancelled, gives up on it.
    func take() async -> WorkspaceReportsAnswer? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (taker: CheckedContinuation<WorkspaceReportsAnswer?, Never>) in
                let given: WorkspaceReportsAnswer?? = phase.withLock { phase in
                    switch phase {
                    case .open:
                        phase = .taking(taker)
                        return .none
                    case .given(let answer):
                        phase = .closed
                        return .some(answer)
                    case .taking, .closed:
                        return .some(nil)
                    }
                }
                if let given { taker.resume(returning: given) }
            }
        } onCancel: {
            drop()
        }
    }

    /// The caller is gone: its wait ends, and an answer given meanwhile is settled as never sent.
    private func drop() {
        let (taker, lost): (CheckedContinuation<WorkspaceReportsAnswer?, Never>?, WorkspaceReportsAnswer?) =
            phase.withLock { phase in
                defer { phase = .closed }
                switch phase {
                case .taking(let taker): return (taker, nil)
                case .given(let answer): return (nil, answer)
                case .open, .closed: return (nil, nil)
                }
            }
        dropped.withLock { $0 = true }
        taker?.resume(returning: nil)
        lost?.settle(false)
        onDrop()
    }
}
