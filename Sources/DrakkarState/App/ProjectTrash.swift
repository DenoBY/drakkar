import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// What Move to Trash… or Delete on <server>… shows before the user agrees: what goes and what would be lost.
package struct ProjectTrashFacts: Sendable, Hashable {
    /// A copy with files not committed.
    package struct Uncommitted: Sendable, Hashable {
        package var copy: String
        package var files: Int
    }

    /// A local branch with commits no remote-tracking branch has.
    package struct Unpushed: Sendable, Hashable {
        package var branch: String
        /// The commits origin does not have; `nil` when the branch is not on origin at all.
        package var commits: Int?
    }

    package var root: URL
    package var name: String
    /// The server of a project that lives only there, whose folder goes; `nil` for this Mac's.
    package var server: String?
    /// The home folder of the machine of ``root``; `nil` when not known.
    package var home: URL?
    /// The server whose place stays, for a project of this Mac that also has one; `nil` for none.
    package var keptOn: String?
    /// The folders of the project's workspaces on the machine.
    package var workspaces: [URL] = []
    /// The folders of its agents' copies there.
    package var copies: [URL] = []
    /// Where new workspaces go on the machine; `nil` for none.
    package var workspacesFolder: URL?
    /// True when the project has a teardown command: the purge runs it in each workspace.
    package var hasTeardown = false
    /// True when Drakkar keeps something of the project: tabs, settings, workspaces.
    package var hasData = false
    /// True while it is open in a window: it closes first.
    package var isOpen = false
    /// Places of the open project with agents that work or wait for an answer.
    package var working: [BusyPlace] = []
    package var uncommitted: [Uncommitted] = []
    package var unpushed: [Unpushed] = []
    /// Why reads of the workspaces, uncommitted files or branches failed, one line each: what was not read goes too,
    /// with no warning of its own.
    package var unread: [String] = []
    /// The agents that keep sessions of the project or its workspaces, which stay.
    package var sessionAgents: [AgentKind] = []
    /// The bytes of the folder, of the workspaces and of the copies, once counted; `nil` before, or when unknown.
    package var folderBytes: Int64?
    package var workspaceBytes: Int64?
    package var copyBytes: Int64?

    /// Creates the facts of the project at `root`, of which nothing is read yet.
    ///
    /// - Parameters:
    ///   - root: The project's folder.
    ///   - name: The project's name.
    ///   - home: The home folder of the machine of `root`; `nil` when not known.
    package init(root: URL, name: String, home: URL?) {
        self.root = root
        self.name = name
        self.home = home
    }

    /// ``root`` as people read it, `~` for the home folder of its machine.
    package var shownRoot: String {
        PathKey.tilde(root, home: home)
    }

    /// Where the sessions of ``sessionAgents`` stay; `nil` when there are none.
    package var sessionsNote: String? {
        let kept = sessionAgents.compactMap(\.definition).compactMap { agent in
            agent.profile.program.map { (name: agent.productName, folder: $0.sessionsFolder) }
        }
        guard let first = kept.first else { return nil }
        let owner = kept.count == 1 ? "\(first.name)’s sessions" : "Sessions"
        let folders = kept.count == 1 ? first.folder : kept.map { "\($0.folder) (\($0.name))" }.sentenceList
        if let server { return "\(owner) on \(server) stay in its \(folders)." }
        return "\(owner) stay in \(folders)."
    }
}

/// A step of a project's purge, for whoever shows it going: the teardown of which workspace runs, or the folder going.
package struct ProjectPurgeProgress: Sendable, Hashable {
    package enum Step: Sendable, Hashable {
        /// The workspace `index` of `count`, from 1, is being deleted: its teardown runs, then it is erased.
        case teardown(index: Int, count: Int)
        /// The folder goes to the Trash, or off the server's disk.
        case folder
        /// The purge is over, whatever came of it.
        case ended
    }

    /// The ``TrashedProjectRecord``.
    package var id: UUID
    package var name: String
    package var step: Step
}

/// Hears each step of a project's purge as it goes, and its end, before the corner's activity shows it.
package protocol ProjectPurgeDelegate: AnyObject {
    func projectPurge(_ progress: ProjectPurgeProgress)
}

/// What a purge left of a project moved to the Trash, for its notice: what stayed and where.
package struct ProjectPurgeLeftover: Sendable, Hashable {
    package var project: String
    package var outcome: String
    /// What stayed and where, such as `Its workspace login-form stayed at ~/…, and its folder with it.`.
    package var detail: String
    /// What Show in Finder shows; `nil` for what stayed on a server.
    package var folder: URL?

    package var title: String { "\(project) \(outcome)" }
}

/// What a purge left that its notice tells of.
private enum PurgeLeftoverPart {
    /// The project's folder.
    case folder
    /// A workspace, and with it the project's folder.
    case workspace
}

/// How a purge ended.
private enum PurgeOutcome {
    /// It went, stopped for good on something the user sees, such as a failed teardown, or left the project the user
    /// opened again: the record goes.
    case over
    /// The machine did not answer: the record stays, for a later try.
    case notReached
}

private nonisolated let projectTrashLog = DrakkarLog(.workspaces)

/// What the projects' trash needs from the app: the servers' parts, the clock, a save once the records changed and
/// the windows of its notices.
@MainActor
protocol ProjectTrashDelegate: AnyObject {
    var now: () -> Date { get }
    var reviews: ReviewCenter? { get }
    var appNoticeWindow: NoticeWindow? { get }
    func scheduleSave()
    func busyPlaces(in project: ProjectStore) -> [BusyPlace]
}

@MainActor
protocol ProjectPurgeRefusals: AnyObject {
    func purgeRefusal(at root: URL, on machine: HostID?) -> ServerFolderRefusal?
}

extension ProjectTrash: ProjectPurgeRefusals {}

@MainActor
protocol ProjectPurgesApp: AnyObject {
    var purgeRefusals: any ProjectPurgeRefusals { get }
}

extension AppStore: ProjectPurgesApp {
    var purgeRefusals: any ProjectPurgeRefusals { projectTrash }
}

/// The projects moved to the Trash or deleted on their server: their records wait for the end of Undo, then their
/// purges run.
@Observable
package final class ProjectTrash {
    /// Projects moved to the Trash or deleted on their server whose purge has not run yet.
    package internal(set) var trashedProjects: [TrashedProjectRecord] = []
    /// The purges of ``trashedProjects`` waiting for their time, or running, by record.
    @ObservationIgnored var projectPurges: [UUID: Task<Void, Never>] = [:]
    /// The records of ``trashedProjects`` whose purge runs now: their Undo is over.
    @ObservationIgnored var purgingProjects: Set<UUID> = []
    /// The corner's activities of the purges that run, by record.
    @ObservationIgnored var purgeActivities: [UUID: ActivityHandle] = [:]
    /// Follows the projects' purges, as tests do.
    @ObservationIgnored package weak var purgeDelegate: (any ProjectPurgeDelegate)?
    @ObservationIgnored let services: StoreServices
    @ObservationIgnored let machines: MachineStore
    @ObservationIgnored let activities: ActivityCenter
    @ObservationIgnored let noticeCenter: NoticeCenter
    @ObservationIgnored let appSettings: AppSettings
    @ObservationIgnored let preferences: Preferences
    /// The list a project leaves for the Trash and its Undo puts it back in.
    @ObservationIgnored let knownProjects: KnownProjects
    /// The trash of deleted workspaces: how long Undo lasts, and the notices of failed teardowns.
    @ObservationIgnored let workspaceTrash: WorkspaceTrash
    /// The tokens this Drakkar's agents carry, which a Delete on a server is told.
    @ObservationIgnored let hookListening: HookListening
    /// The open projects, which a project moved to the Trash leaves.
    @ObservationIgnored let appWindows: AppWindows
    @ObservationIgnored let agentPrograms: AgentPrograms
    /// The app, which knows the servers.
    @ObservationIgnored weak var delegate: (any ProjectTrashDelegate)?

    init(
        services: StoreServices,
        machines: MachineStore,
        activities: ActivityCenter,
        noticeCenter: NoticeCenter,
        appSettings: AppSettings,
        preferences: Preferences,
        knownProjects: KnownProjects,
        workspaceTrash: WorkspaceTrash,
        hookListening: HookListening,
        appWindows: AppWindows,
        agentPrograms: AgentPrograms
    ) {
        self.services = services
        self.machines = machines
        self.activities = activities
        self.noticeCenter = noticeCenter
        self.appSettings = appSettings
        self.preferences = preferences
        self.knownProjects = knownProjects
        self.workspaceTrash = workspaceTrash
        self.hookListening = hookListening
        self.appWindows = appWindows
        self.agentPrograms = agentPrograms
    }

    private func now() -> Date {
        delegate?.now() ?? Date()
    }

    private func scheduleSave() {
        delegate?.scheduleSave()
    }
}

/// Move to Trash… and Delete on <server>…: the row leaves the list at once and the record waits for the end of Undo;
/// nothing on disk changes before. The purge then deletes each workspace and agent's copy, teardown first, moves the
/// folder to the Trash (off the disk on a server) and erases what Drakkar kept of the project.
extension ProjectTrash {
    /// How long a purge that could not reach its machine waits before it tries again.
    static let purgeRetry: Duration = .seconds(300)

    /// Reads what moving the project at `root` to the Trash would take and lose, without the sizes
    /// (``countSizes(of:)``).
    ///
    /// - Returns: The facts; `nil` when the list has no project at `root`.
    package func projectTrashFacts(of root: URL) async -> ProjectTrashFacts? {
        guard let known = knownProjects.knownProject(at: root) else { return nil }
        let machine = knownProjects.serverOnlyHost(ofProjectAt: root)
        var facts = ProjectTrashFacts(root: root, name: known.name, home: machines.home(of: machine))
        facts.server = machine.flatMap(machines.serverName(of:))
        if machine == nil, let first = known.places.first { facts.keptOn = machines.serverName(of: first.hostId) }
        guard let (services, client) = machineParts(of: root, on: machine) else { return facts }
        if let open = appWindows.project(at: root) {
            facts.isOpen = true
            facts.working = delegate?.busyPlaces(in: open) ?? []
        }
        let places = HostPlaces(client: client)
        let rootRead: PlaceFacts?
        do {
            rootRead = try await places.info(root.path(percentEncoded: false))
        } catch {
            rootRead = nil
            facts.unread.append(Self.unreadReason(error))
        }
        let preferences = await loadPreferences(of: root, on: machine, services: services)
        facts.hasTeardown = !(preferences.teardownCommand ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        await readWorkspaces(of: root, isRepository: rootRead?.repository != nil, services: services, into: &facts)
        facts.hasData =
            facts.isOpen || knownProjects.savedLayout(for: root) != nil || !preferences.isEmpty
            || !facts.workspaces.isEmpty
            || !facts.copies.isEmpty
        if let repository = rootRead?.repository, repository.uncommitted > 0 {
            facts.uncommitted.append(
                ProjectTrashFacts.Uncommitted(copy: repository.branch ?? known.name, files: repository.uncommitted)
            )
        }
        let git = HostGitClient(client: client)
        for copy in facts.workspaces + facts.copies {
            await Self.readUncommitted(of: copy, places: places, git: git, into: &facts)
        }
        if let branches = rootRead?.repository?.branchesOnlyHere {
            await Self.readUnpushed(branches, in: root, git: git, into: &facts)
        }
        facts.sessionAgents = await sessionAgents(
            of: [root] + facts.workspaces + facts.copies,
            on: machine,
            client: client
        )
        return facts
    }

    /// The agents with sessions in `folders`; the installed ones when their machine does not tell.
    private func sessionAgents(of folders: [URL], on machine: HostID?, client: HostClient) async -> [AgentKind] {
        do {
            return try await HostProjectFinder(client: client).agents(in: folders)
        } catch {
            return machine == nil ? agentPrograms.installed : AgentKind.offered(for: .servers)
        }
    }

    /// The facts with the bytes of the folder, the workspaces and the copies counted on their machine.
    package func countSizes(of facts: ProjectTrashFacts) async -> ProjectTrashFacts {
        guard let (_, client) = machineParts(of: facts.root, on: knownProjects.serverOnlyHost(ofProjectAt: facts.root))
        else {
            return facts
        }
        let files = HostProjectFiles(client: client).serving(project: facts.root)
        func bytes(_ folders: [URL]) async -> Int64? {
            var total: Int64 = 0
            for folder in folders { total += (try? await files.folderSize(of: folder)) ?? 0 }
            return total
        }
        var counted = facts
        counted.folderBytes = (try? await files.folderSize(of: facts.root)) ?? nil
        counted.workspaceBytes = await bytes(facts.workspaces)
        counted.copyBytes = await bytes(facts.copies)
        return counted
    }

    /// Takes the project of `facts` off the list for the Trash: the row goes (a project with a place on a server stays
    /// as a project of that server), and its purge waits for the end of Undo.
    ///
    /// - Parameters:
    ///   - facts: What the dialog showed.
    ///   - window: Where its notice with Undo shows; `nil` for the window in front.
    /// - Returns: The removal, `nil` when the list has no project there.
    @discardableResult
    package func moveProjectToTrash(_ facts: ProjectTrashFacts, noticeIn window: NoticeWindow? = nil)
        -> RemovedProject?
    {
        let key = PathKey.normalized(facts.root)
        guard let index = knownProjects.all.firstIndex(where: { PathKey.normalized($0.root) == key }) else {
            return nil
        }
        if let open = appWindows.project(at: facts.root) { appWindows.closeProject(open) }
        let project = knownProjects.all[index]
        let machine = knownProjects.serverOnlyHost(ofProjectAt: facts.root)
        var stays: Project?
        if machine == nil, let first = project.places.first, knownProjects.knownProject(at: first.path) == nil {
            stays = Project(
                root: first.path,
                name: project.name,
                group: project.group,
                lastOpened: project.lastOpened,
                projectId: project.projectId,
                places: Array(project.places.dropFirst()),
                rootHost: first.hostId
            )
        }
        if let stays { knownProjects.all[index] = stays } else { knownProjects.all.remove(at: index) }
        let record = TrashedProjectRecord(
            project: project,
            index: index,
            purgeAt: now().addingTimeInterval(Self.seconds(workspaceTrash.trash.undo)),
            machine: machine,
            stays: stays
        )
        trashedProjects.append(record)
        scheduleSave()
        schedulePurge(record)
        let (title, detail) = Self.trashWords(facts, keeps: stays != nil)
        let removed = RemovedProject(
            id: record.id,
            kind: .trash,
            project: project,
            index: index,
            title: title,
            detail: detail
        )
        noticeCenter.post(
            .projectRemoved(removed),
            category: nil,
            in: window ?? delegate?.appNoticeWindow,
            actionsLastUntil: noticeCenter.clock.now() + workspaceTrash.trash.undo
        )
        return removed
    }

    /// The notice's words: `Primrose moved to the Trash` and what goes with it.
    private static func trashWords(_ facts: ProjectTrashFacts, keeps: Bool) -> (String, String) {
        if let server = facts.server {
            return ("\(facts.name) deleted on \(server)", "Erased from \(server)’s disk in 2 minutes.")
        }
        if keeps, let server = facts.keptOn {
            return ("\(facts.name) moved to the Trash on this Mac", "Its place on \(server) stays.")
        }
        let count = facts.workspaces.count
        guard count > 0 else { return ("\(facts.name) moved to the Trash", "") }
        let with = plural(count, "workspace") + " with it"
        let teardown = count == 1 ? "; its teardown runs in 2 minutes." : "; their teardown runs in 2 minutes."
        return ("\(facts.name) moved to the Trash", with + (facts.hasTeardown ? teardown : "."))
    }

    /// Undo of a removal's notice: puts the row back where it was and in its group, or, for a project moved to the
    /// Trash, gives it back whole while its purge has not started.
    package func undoProjectRemoval(_ removed: RemovedProject) {
        switch removed.kind {
        case .list: knownProjects.putBack(removed.project, at: removed.index)
        case .trash: undoTrash(removed.id)
        }
    }

    /// Whether the Undo of `removed` can still run: the row is not back yet, and a project moved to the Trash is not
    /// being purged.
    func canUndo(_ removed: RemovedProject) -> Bool {
        switch removed.kind {
        case .list: knownProjects.knownProject(at: removed.project.root) == nil
        case .trash: trashedProjects.contains { $0.id == removed.id } && !purgingProjects.contains(removed.id)
        }
    }

    /// Gives a project moved to the Trash back whole while its purge has not started: nothing on disk changed.
    func undoTrash(_ id: UUID) {
        guard !purgingProjects.contains(id), let at = trashedProjects.firstIndex(where: { $0.id == id }) else { return }
        let record = trashedProjects.remove(at: at)
        projectPurges.removeValue(forKey: id)?.cancel()
        let stays = record.stays.map { PathKey.normalized($0.root) }
        if let stays, let index = knownProjects.all.firstIndex(where: { PathKey.normalized($0.root) == stays }) {
            knownProjects.all.remove(at: index)
        }
        knownProjects.putBack(record.project, at: record.index)
        scheduleSave()
    }

    // MARK: - Purge

    /// Starts the purge of every record whose purge is not waiting yet: at its time, at once when it is overdue.
    func schedulePurges() {
        for record in trashedProjects where projectPurges[record.id] == nil { schedulePurge(record) }
    }

    private func schedulePurge(_ record: TrashedProjectRecord, after wait: Duration? = nil) {
        let wait = wait ?? .seconds(max(0, record.purgeAt.timeIntervalSince(now())))
        projectPurges[record.id] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.purgeProject(record.id)
        }
    }

    /// Purges a project moved to the Trash: its workspaces, then its folder, then what Drakkar kept of it.
    private func purgeProject(_ id: UUID) async {
        guard let record = trashedProjects.first(where: { $0.id == id }), purgingProjects.insert(id).inserted else {
            return
        }
        defer { purgingProjects.remove(id) }
        let outcome: PurgeOutcome
        // Opened again before its Undo ended: the user wants it, and it stays.
        if isWantedAgain(record) {
            outcome = .over
        } else {
            let server = record.machine.flatMap(machines.serverName(of:))
            purgeActivities[id] = activities.begin(
                "Erasing \(record.project.name)",
                on: server.map(ActivityMachine.server) ?? .thisMac,
                place: record.project.name,
                by: .automatic,
                afterQuit: .catchesUpOnLaunch
            )
            if let machine = record.machine {
                outcome = await purgeOnServer(record, machine)
            } else {
                outcome = await purgeOnThisMac(record)
            }
        }
        tellPurge(ProjectPurgeProgress(id: id, name: record.project.name, step: .ended))
        // Stopped by quitting: the record stays, and the next launch goes on from where it is.
        guard !Task.isCancelled else { return }
        switch outcome {
        case .over:
            projectPurges[id] = nil
            trashedProjects.removeAll { $0.id == id }
            scheduleSave()
        case .notReached:
            schedulePurge(record, after: Self.purgeRetry)
        }
    }

    /// Tells a step of a purge: ``purgeDelegate`` gets it first, then the corner's activity shows it; the end takes
    /// the activity out of the corner.
    private func tellPurge(_ progress: ProjectPurgeProgress) {
        purgeDelegate?.projectPurge(progress)
        let activity = purgeActivities[progress.id]
        switch progress.step {
        case .teardown(let index, let count):
            activity?.update {
                $0.title = "Erasing \(progress.name) · teardown \(index) of \(count)"
                $0.progress = .steps(index - 1, of: count + 1)
            }
        case .folder:
            activity?.update {
                $0.title = "Erasing \(progress.name)"
                $0.detail = "the folder"
                if case .steps(_, let total)? = $0.progress { $0.progress = .steps(total - 1, of: total) }
            }
        case .ended:
            purgeActivities.removeValue(forKey: progress.id)?.end()
        }
    }

    private func purgeOnThisMac(_ record: TrashedProjectRecord) async -> PurgeOutcome {
        let root = record.project.root
        guard await services.files.isFolder(root) == true else {
            eraseData(of: record, services: services)
            return .over
        }
        if let stayed = await eraseWorkspaces(of: record, services: services, client: machines.thisMac.client) {
            return stayed
        }
        // Re-check after await: opened again while its workspaces went, the folder stays with what Drakkar keeps.
        guard !isWantedAgain(record) else { return .over }
        tellPurge(ProjectPurgeProgress(id: record.id, name: record.project.name, step: .folder))
        do {
            try await HostProjectFiles(client: machines.thisMac.client).serving(project: root).trash(root)
        } catch {
            projectTrashLog.error("A project's folder did not go to the Trash", error: error)
            tell(.folder, at: root, of: record)
            return .over
        }
        eraseData(of: record, services: services)
        return .over
    }

    private func purgeOnServer(_ record: TrashedProjectRecord, _ machine: HostID) async -> PurgeOutcome {
        let root = record.project.root
        guard let (services, client) = machineParts(of: root, on: machine) else { return .notReached }
        if let stayed = await eraseWorkspaces(of: record, services: services, client: client) { return stayed }
        // Re-check after await: opened again while its workspaces went, the folder stays with what Drakkar keeps.
        guard !isWantedAgain(record) else { return .over }
        tellPurge(ProjectPurgeProgress(id: record.id, name: record.project.name, step: .folder))
        let places = HostPlaces(client: client)
        let path = root.path(percentEncoded: false)
        do {
            let removal: PlaceRemoval
            do {
                removal = try await places.remove(path)
            } catch .place(.notAPlace) {
                // A folder opened on the server as it was is no place of the host yet: it becomes one to go as one.
                _ = try await places.open(record.project.projectId, at: path)
                removal = try await places.remove(path)
            }
            try await places.purge(removal.id)
        } catch .offline {
            return .notReached
        } catch {
            projectTrashLog.error("A project's folder on a server was not erased", error: error)
            tell(.folder, at: root, of: record)
            return .over
        }
        eraseData(of: record, services: services)
        return .over
    }

    /// Deletes every workspace and agent's copy of the project of `record` on its machine, each purged at once:
    /// teardown, then the folder; workspaces first, as each takes the copies inside it.
    ///
    /// - Returns: `nil` when all went; else how the purge ends, the folder kept: a teardown that failed shows its
    ///   notice, and the workspace waits in the trash; a workspace that stayed for another reason shows one of its
    ///   own; a project opened again meanwhile keeps the rest.
    private func eraseWorkspaces(
        of record: TrashedProjectRecord,
        services: StoreServices,
        client: HostClient
    ) async -> PurgeOutcome? {
        let root = record.project.root
        let deletes = HostWorkspaceDeletes(client: client)
        // Workspaces deleted before, whose Undo still runs, go first: their teardown needs the repository in place,
        // and the repository still counts them among its worktrees.
        let waiting = await services.worktrees.trashedWorktrees(settings: appSettings.settings, projects: [root])
        if !waiting.isEmpty {
            // Re-check after await: opened again meanwhile, they wait for the end of their own Undo.
            guard !isWantedAgain(record) else { return .over }
            let purged = await deletes.purge(waiting, teardown: .run(limit: TrashKeeper.teardownLimit))
            workspaceTrash.notePurge(purged)
            guard Self.erased(waiting, by: purged) else { return .over }
        }
        let layout: WorktreeLayout
        let entries: [ClassifiedWorktree]
        switch await worktrees(of: root, services: services) {
        case .success(let read): (layout, entries) = read
        case .failure(let error): return await unlisted(record, error: error, client: client)
        }
        let going = entries.filter(\.kind.isWorkspace) + entries.filter(Self.isCopy)
        guard !going.isEmpty else { return nil }
        let preferences = await loadPreferences(of: root, on: record.machine, services: services)
        for (index, entry) in going.enumerated() {
            let step = ProjectPurgeProgress.Step.teardown(index: index + 1, count: going.count)
            tellPurge(ProjectPurgeProgress(id: record.id, name: record.project.name, step: step))
            // A copy inside a workspace went with it.
            guard await services.files.isFolder(entry.worktree.path) == true else { continue }
            // Re-check after await: opened again meanwhile, the project keeps the workspaces not deleted yet.
            guard !isWantedAgain(record) else { return .over }
            let name = entry.worktree.path.lastPathComponent
            let request = WorkspaceDeleteRequest(
                project: root,
                layout: layout,
                workspace: entry.worktree.path,
                caller: "",
                told: DeleteTold(
                    name: name,
                    toolName: name,
                    mergedTip: nil,
                    agentFilesBaseName: nil,
                    preferences: preferences,
                    branchChoice: .keep,
                    agentTokens: hookListening.agentTokens.sorted()
                )
            )
            if let stopped = await deleteNow(request, of: record, through: deletes) { return stopped }
        }
        return nil
    }

    /// How the purge of `record` goes on when git did not list its worktrees: a folder without git has none, and
    /// goes; a repository keeps its folder, as its workspaces outside it would stay with no project to find them.
    ///
    /// - Returns: `nil` for a folder without git; else how the purge ends.
    private func unlisted(_ record: TrashedProjectRecord, error: any Error, client: HostClient) async -> PurgeOutcome? {
        let root = record.project.root
        do {
            guard try await HostPlaces(client: client).info(root.path(percentEncoded: false)).repository != nil else {
                return nil
            }
        } catch .offline {
            return .notReached
        } catch {
            projectTrashLog.error("A purged project's folder was not read", error: error)
        }
        projectTrashLog.error("The workspaces of a purged project were not listed", error: error)
        tell(.folder, at: root, of: record)
        return .over
    }

    /// Deletes one workspace of the project of `record` as the user agreed to lose its work, and purges it at once.
    ///
    /// - Returns: `nil` when it went; else how the project's purge ends.
    private func deleteNow(
        _ request: WorkspaceDeleteRequest,
        of record: TrashedProjectRecord,
        through deletes: HostWorkspaceDeletes
    ) async -> PurgeOutcome? {
        let choice = RemovalChoice(
            confirmedLosingWork: true,
            confirmedBusy: true,
            deleteBranch: .keep,
            copyBranches: .keep
        )
        do {
            guard case .facts(let facts) = try await deletes.facts(request) else {
                projectTrashLog.error("A workspace of a purged project was refused its Delete")
                tell(.workspace, at: request.workspace, of: record)
                return .over
            }
            // Re-check after await: opened again meanwhile, the project keeps this workspace.
            guard !isWantedAgain(record) else { return .over }
            let confirmed = DeleteConfirmation(
                key: facts.key,
                snapshot: facts.snapshot,
                lostAgentFiles: facts.lostAgentFiles,
                choice: choice
            )
            // The host keeps the batch its usual time; the purge right below takes it first.
            let done = try await deletes.deleteNow(
                request,
                id: UUID(),
                undo: TrashKeeper.undoWindow,
                confirmed: confirmed
            )
            guard done.approval == nil, case .removed(let result, _) = done.outcome else {
                projectTrashLog.error("A workspace of a purged project stayed")
                tell(.workspace, at: request.workspace, of: record)
                return .over
            }
            guard !result.trashed.isEmpty else { return nil }
            let purged = await deletes.purge(result.trashed, teardown: .run(limit: TrashKeeper.teardownLimit))
            workspaceTrash.notePurge(purged)
            guard Self.erased(result.trashed, by: purged) else {
                // A failed teardown has a notice of its own.
                if !purged.failures.contains(where: { $0.record.failedTeardown != nil }) {
                    tell(.workspace, at: request.workspace, of: record)
                }
                return .over
            }
            return nil
        } catch .offline {
            return .notReached
        } catch {
            projectTrashLog.error("A workspace of a purged project was not deleted", error: error)
            tell(.workspace, at: request.workspace, of: record)
            return .over
        }
    }

    /// Erases what Drakkar keeps of the project of `record`: its saved tabs and review notes, and, unless its place on
    /// a server stays, its settings and Backlog.
    private func eraseData(of record: TrashedProjectRecord, services: StoreServices) {
        let root = record.project.root
        _ = knownProjects.takeSavedLayout(for: root)
        delegate?.reviews?.forgetNotes(ofProject: root)
        scheduleSave()
        guard record.stays == nil else { return }
        if record.machine == nil {
            preferences.remember(ProjectPreferences(root: root))
        } else if let storage = services.preferences {
            Task {
                guard
                    let entry = await storage.load()?.first(where: {
                        PathKey.normalized($0.root) == PathKey.normalized(root)
                    })
                else { return }
                storage.keep(ProjectPreferences(root: entry.root), previous: entry)
            }
        }
        if let backlog = services.backlog {
            let key = PathKey.normalized(root)
            Task {
                guard let kept = await backlog.load(project: key), !kept.tasks.isEmpty else { return }
                backlog.keep(Backlog(tasks: [], nextNumber: kept.nextNumber), project: key, previous: kept)
            }
        }
    }

    // MARK: - Opened again

    /// True when the project of `record` is listed or open again: the user opened it while its Undo ran, and it is
    /// theirs again.
    private func isWantedAgain(_ record: TrashedProjectRecord) -> Bool {
        knownProjects.knownProject(at: record.project.root) != nil || appWindows.project(at: record.project.root) != nil
    }

    /// Drops the records, and stops the purges not started yet, of the project at `root` on `machine`, opened again: a
    /// later Remove from list or Move to Trash must not find a purge still waiting to erase it.
    ///
    /// - Parameters:
    ///   - root: The project's root on its machine.
    ///   - machine: Its server; `nil` for this Mac.
    func forgetTrash(ofProjectAt root: URL, on machine: HostID?) {
        let key = PathKey.normalized(root)
        let dropped = Set(
            trashedProjects.filter {
                $0.machine == machine && PathKey.normalized($0.project.root) == key && !purgingProjects.contains($0.id)
            }.map(\.id)
        )
        guard !dropped.isEmpty else { return }
        for id in dropped { projectPurges.removeValue(forKey: id)?.cancel() }
        trashedProjects.removeAll { dropped.contains($0.id) }
        scheduleSave()
    }

    /// Tells why the project at `root` on `machine` does not open: its purge runs, and would delete the workspaces and
    /// the folder of the project the user works in.
    ///
    /// - Parameters:
    ///   - root: The project's root on its machine.
    ///   - machine: Its server; `nil` for this Mac.
    /// - Returns: The refusal; `nil` when it may open.
    func purgeRefusal(at root: URL, on machine: HostID?) -> ServerFolderRefusal? {
        let key = PathKey.normalized(root)
        let purging = trashedProjects.first {
            purgingProjects.contains($0.id) && $0.machine == machine && PathKey.normalized($0.project.root) == key
        }
        guard let purging else { return nil }
        return .beingErased(project: purging.project.name, server: machine.flatMap(machines.serverName(of:)))
    }

    /// Refuses to open the project at `root` on this Mac while its purge runs, and says so.
    ///
    /// - Parameters:
    ///   - root: The project's root.
    ///   - window: Where the notice shows; `nil` for the window in front, else Welcome.
    /// - Returns: True when its purge runs: the project does not open.
    func refusesOpeningWhilePurged(_ root: URL, noticeIn window: NoticeWindow?) -> Bool {
        guard let refusal = purgeRefusal(at: root, on: nil) else { return false }
        noticeCenter.post(
            .message(NoticeMessage(.error, title: WelcomeStore.words(of: refusal, root))),
            category: nil,
            in: window ?? delegate?.appNoticeWindow ?? .welcome
        )
        return true
    }

    // MARK: - Leftovers

    /// Tells the user what the purge of the project of `record` left at `path`.
    private func tell(_ part: PurgeLeftoverPart, at path: URL, of record: TrashedProjectRecord) {
        let name = record.project.name
        let shown: String
        let outcome: String
        if let machine = record.machine {
            let server = machines.serverName(of: machine) ?? "its server"
            outcome = "not deleted on \(server)"
            shown = PathKey.plain(path) + " on \(server)"
        } else {
            outcome = "not moved to the Trash"
            shown = machines.shownPath(path, on: nil)
        }
        let detail =
            switch part {
            case .folder: "Its folder stayed at \(shown)."
            case .workspace: "Its workspace \(path.lastPathComponent) stayed at \(shown), and its folder with it."
            }
        noticeCenter.post(
            .purgeLeftover(
                ProjectPurgeLeftover(
                    project: name,
                    outcome: outcome,
                    detail: detail,
                    folder: record.machine == nil ? path : nil
                )
            ),
            category: .app,
            from: NoticeSource(projectName: name),
            in: delegate?.appNoticeWindow ?? .welcome
        )
    }

    // MARK: - Machines

    /// The services and the host's client of the machine of the project at `root`: this Mac's for `nil`, else the
    /// server's while it answers.
    private func machineParts(of root: URL, on machine: HostID?) -> (StoreServices, HostClient)? {
        guard let machine else { return (services, machines.thisMac.client) }
        guard let name = machines.serverName(of: machine), let link = machines.link(of: name),
            let parts = ServerStoreParts(
                for: ProjectPlace(hostId: machine, path: root),
                machines: machines,
                services: services
            ),
            parts.isReached
        else { return nil }
        return (parts.services, link.client)
    }

    /// Whether the purge erased the folder of every one of `trashed`: a branch it kept for new commits stops nothing.
    private static func erased(_ trashed: [TrashedWorktree], by purge: PurgeResult) -> Bool {
        let gone = Set(purge.erased.map(\.recordFile))
        return trashed.allSatisfy { gone.contains($0.recordFile) }
    }

    /// The project's settings on its machine: this Mac keeps them for its projects, a server for the projects that live
    /// there.
    private func loadPreferences(of root: URL, on machine: HostID?, services: StoreServices) async
        -> ProjectPreferences
    {
        guard machine != nil else { return preferences.preferences(for: root) }
        let key = PathKey.normalized(root)
        return await services.preferences?.load()?.first { PathKey.normalized($0.root) == key }
            ?? ProjectPreferences(root: root)
    }

    /// The layout and worktrees of the repository at `root`, the main checkout and others' worktrees left out; a
    /// failure for a folder without git too.
    private func worktrees(of root: URL, services: StoreServices) async
        -> Result<(WorktreeLayout, [ClassifiedWorktree]), any Error>
    {
        let layout: WorktreeLayout
        let inventory: Inventory
        do {
            layout = try await services.worktrees.layout(for: root, settings: appSettings.settings)
            inventory = try await services.inventory.workspaces(of: root, layout: layout)
        } catch {
            return .failure(error)
        }
        // The open project follows its list itself; a closed one is not followed on.
        if appWindows.project(at: root) == nil { await services.inventory.unfollow(root) }
        return .success((layout, inventory.entries.filter { $0.kind != .main && $0.kind != .external }))
    }

    private static func isCopy(_ entry: ClassifiedWorktree) -> Bool {
        if case .agent = entry.kind { true } else { false }
    }

    /// Reads the workspaces and agents' copies of the project at `root`, and where new workspaces go; a failed read of
    /// a repository is noted in `facts.unread`.
    private func readWorkspaces(
        of root: URL,
        isRepository: Bool,
        services: StoreServices,
        into facts: inout ProjectTrashFacts
    ) async {
        switch await worktrees(of: root, services: services) {
        case .success(let (layout, entries)):
            facts.workspaces = entries.filter(\.kind.isWorkspace).map(\.worktree.path)
            facts.copies = entries.filter(Self.isCopy).map(\.worktree.path)
            facts.workspacesFolder =
                layout.root.map { $0.appending(path: layout.repoKey, directoryHint: .isDirectory) }
                ?? root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory)
        case .failure(let error):
            // A folder without git has no workspaces to read; a root not read at all is noted already.
            if isRepository { facts.unread.append(Self.unreadReason(error)) }
        }
    }

    /// Reads the files not committed in the workspace or copy at `copy`; a failed read is noted in `facts.unread`.
    private static func readUncommitted(
        of copy: URL,
        places: HostPlaces,
        git: HostGitClient,
        into facts: inout ProjectTrashFacts
    ) async {
        let read: PlaceFacts
        do {
            read = try await places.info(copy.path(percentEncoded: false))
        } catch {
            facts.unread.append(unreadReason(error))
            return
        }
        guard let repository = read.repository else {
            // A workspace's folder git cannot read as a repository: git's own words say why.
            if read.exists, let why = await whyUnread(copy, git: git) { facts.unread.append(why) }
            return
        }
        guard repository.uncommitted > 0 else { return }
        facts.uncommitted.append(
            ProjectTrashFacts.Uncommitted(copy: copy.lastPathComponent, files: repository.uncommitted)
        )
    }

    /// Reads which of `branches`, local ones with commits no remote-tracking branch has, origin has at all, and how
    /// many commits it lacks; a read that fails is noted in `facts.unread`.
    private static func readUnpushed(
        _ branches: [String],
        in root: URL,
        git: HostGitClient,
        into facts: inout ProjectTrashFacts
    ) async {
        for branch in branches {
            var commits: Int?
            do {
                if try await git.remoteBranchExists(branch, remote: "origin", in: root) {
                    commits = try await git.unpushedCommits(of: branch, in: root).count
                }
            } catch {
                facts.unread.append(Self.unreadReason(error))
            }
            facts.unpushed.append(ProjectTrashFacts.Unpushed(branch: branch, commits: commits))
        }
    }

    /// Why git cannot read the folder at `copy` as a repository, `nil` when it can.
    private static func whyUnread(_ copy: URL, git: HostGitClient) async -> String? {
        do {
            _ = try await git.status(in: copy)
            return nil
        } catch {
            return unreadReason(error)
        }
    }

    /// The first line of why a read failed, git's own words after `git: `.
    static func unreadReason(_ error: any Error) -> String {
        let gitError: GitError? =
            switch error {
            case let error as GitError: error
            case WorktreeError.git(let error): error
            case HostError.git(let error): error
            default: nil
            }
        let message = gitError.map { "git: " + $0.sentence } ?? ErrorText.of(error)
        return String(message.split(whereSeparator: \.isNewline).first ?? "")
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
