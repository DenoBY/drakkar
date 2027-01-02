import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol AgentWorktreesEngine: AreaEngine {
    var openTurns: [String: AgentTurn] { get }
}

extension HostEngine: AgentWorktreesEngine {}

/// The agents' worktrees under a workspace, their states read by the rules of the Mac's sidebar.
///
/// A list costs no git. The states are read only when asked for, one workspace at a time: git runs twice for each
/// worktree, and for its commits only once they moved.
actor AgentWorktrees {
    private struct Copy {
        var entry: ClassifiedWorktree
        var project: ToolProject
        /// The folder of the row it is shown in: its own, or of the copies of several repositories together.
        var row: URL
    }

    private struct Tips: Hashable {
        var revision: String
        var target: String
    }

    private struct Recent {
        var at: ContinuousClock.Instant
        var workFolders: Set<AgentWorkFolders>
        var worktrees: [AgentWorktree]
    }

    private static let gitsAtOnce = 4
    private static let mostHolds = 256
    /// Several screens, or several devices, ask at once.
    private static let freshness = Duration.seconds(2)

    private let addresses: WorkspaceAddresses
    private let places: AgentPlaces
    private let git: CLIGitClient
    private let occupancy: any WorktreeOccupancy
    private let agentFiles: any AgentFilesSyncing
    private let agents: AgentRegistry
    private let engine: EngineReach<any AgentWorktreesEngine>
    private let log: DrakkarLog

    private var holds: [Tips: ParentHold] = [:]
    private var recent: [String: Recent] = [:]
    private var last: Task<Void, Never>?

    init(
        addresses: WorkspaceAddresses,
        places: AgentPlaces,
        git: CLIGitClient,
        occupancy: any WorktreeOccupancy,
        agentFiles: any AgentFilesSyncing,
        agents: AgentRegistry,
        engine: EngineReach<any AgentWorktreesEngine>,
        log: DrakkarLog
    ) {
        self.addresses = addresses
        self.places = places
        self.git = git
        self.occupancy = occupancy
        self.agentFiles = agentFiles
        self.agents = agents
        self.engine = engine
        self.log = log
    }

    nonisolated func counts(in project: ToolProject) async -> [String: Int] {
        var members: [String: ToolProject] = [:]
        var counts: [String: Int] = [:]
        for workspace in [project.main] + project.workspaces {
            let copies = await copies(under: workspace, of: project, readSoFar: &members)
            counts[workspace.key] = Set(copies.map { PathKey.normalized($0.row) }).count
        }
        return counts
    }

    func worktrees(under address: WorkspaceAddress) async throws(HostError) -> [AgentWorktree] {
        let found = try await addresses.find(address)
        let key = found.workspace.key
        let before = last
        let reading = Task {
            await before?.value
            return await read(found, as: key)
        }
        last = Task { _ = await reading.value }
        return await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
    }

    private func read(_ found: WorkspaceAddresses.Found, as key: String) async -> [AgentWorktree] {
        let folders = await workFolders()
        if let known = recent[key], known.workFolders == folders, known.at.duration(to: .now) < Self.freshness {
            return known.worktrees
        }
        var members: [String: ToolProject] = [:]
        let copies = await copies(under: found.workspace, of: found.project, readSoFar: &members)
        let worktrees = await worktrees(of: copies, workFolders: folders)
        let isWholeRead = !Task.isCancelled
        guard isWholeRead else { return worktrees }
        recent = recent.filter { $0.value.at.duration(to: .now) < Self.freshness }
        recent[key] = Recent(at: .now, workFolders: folders, worktrees: worktrees)
        return worktrees
    }

    // MARK: - Which there are

    private nonisolated func copies(
        under workspace: ToolWorkspace,
        of project: ToolProject,
        readSoFar members: inout [String: ToolProject]
    ) async -> [Copy] {
        guard let group = workspace.group else {
            let parent = workspace.isMain ? nil : workspace.key
            return Self.copies(under: parent, in: project).map {
                Copy(entry: $0, project: project, row: $0.worktree.path)
            }
        }
        var copies: [Copy] = []
        for member in group.members {
            let root = PathKey.plain(member.project)
            if members[root] == nil {
                do {
                    members[root] = try await addresses.read(AgentWorkspace(project: root, folder: root))
                } catch {
                    log.error("A project of a workspace was not read for its agents' worktrees", error: error)
                }
            }
            guard let project = members[root] else { continue }
            copies += Self.copies(under: PathKey.normalized(member.worktree), in: project).map { entry in
                let row = WorkspaceGroup.copyFolder(of: entry.worktree.path, project: member.project, root: group.root)
                return Copy(entry: entry, project: project, row: row)
            }
        }
        let known = Set(copies.map { PathKey.normalized($0.entry.worktree.path) })
        for entry in Self.copies(under: workspace.key, in: project)
        where !known.contains(PathKey.normalized(entry.worktree.path)) {
            copies.append(Copy(entry: entry, project: project, row: entry.worktree.path))
        }
        return copies
    }

    private static func copies(under parent: String?, in project: ToolProject) -> [ClassifiedWorktree] {
        guard let listed = project.listed else { return [] }
        let workspacesAndTheirProjects = Set(
            listed.entries.filter(\.kind.isWorkspace).map { PathKey.normalized($0.worktree.path) }
        )
        let groups = Set(project.workspaces.filter { $0.group != nil }.map(\.key))
        return project.agentWorktrees.compactMap(\.entry).filter { entry in
            if project.shownAsCopies[PathKey.normalized(entry.worktree.path)] != nil,
                let key = entry.parent.map(PathKey.normalized), groups.contains(key)
            {
                return key == parent
            }
            let made = listed.copyParent(of: entry, root: project.root, workspaces: workspacesAndTheirProjects)
            return made.map(PathKey.normalized) == parent
        }
    }

    // MARK: - How they are

    private func worktrees(of copies: [Copy], workFolders: Set<AgentWorkFolders>) async -> [AgentWorktree] {
        let present = copies.filter { !$0.entry.worktree.isPrunable }
        let busy = await busyReasons(of: present, running: await runningSubagents(), workFolders: workFolders)
        var tips: [String: [BranchRef]] = [:]
        for project in present.map(\.project) where tips[project.key] == nil {
            tips[project.key] = (try? await git.refs(in: project.root)) ?? []
        }
        let works = await works(of: present, tips: tips)
        var rows: [String: [Copy]] = [:]
        var order: [String] = []
        for copy in copies {
            let key = PathKey.normalized(copy.row)
            if rows[key] == nil { order.append(key) }
            rows[key, default: []].append(copy)
        }
        return order.compactMap { key in
            rows[key].flatMap { parts in row(of: parts, busy: busy, works: works) }
        }
    }

    private func name(of copy: Copy) -> String {
        let folder = copy.row.lastPathComponent
        let name = agents.copyRowName(
            branch: copy.entry.worktree.branch,
            madeOn: copy.entry.marker?.branch,
            folder: folder
        )
        return agents.subagentCopyNames.shortName(name, folder: folder)
    }

    private func row(of parts: [Copy], busy: [URL: [BusyReason]], works: [URL: CopyWork]) -> AgentWorktree? {
        guard let first = parts.first, case .agent(let owner) = first.entry.kind else { return nil }
        let present = parts.filter { !$0.entry.worktree.isPrunable }
        let states = present.compactMap { part -> AgentCopyState? in
            let path = part.entry.worktree.path
            let work = works[path]
            let state = AgentCopyState(owner: owner, busy: busy[path] ?? [], work: work ?? CopyWork())
            return work == nil && state != .working ? nil : state
        }
        let held = present.compactMap { works[$0.entry.worktree.path] }
        let state = AgentCopyState.rollup(states).map(AgentWorktree.State.init)
        let onlyAgentFiles =
            held.contains(where: \.holdsOnlyAgentFiles)
            && !held.contains { work in
                work.exists && !work.holdsOnlyAgentFiles
            }
        let asked = first.project.agentOfWorktree[PathKey.normalized(first.entry.worktree.path)]
        let pane = asked ?? first.entry.marker?.paneID
        return AgentWorktree(
            id: Self.id(ofRow: first.row),
            name: parts.count > 1 ? first.row.lastPathComponent : name(of: first),
            branch: first.entry.worktree.branch,
            agentName: owner.displayName,
            agentID: pane.flatMap { places.isPlaced($0) ? $0 : nil },
            isOfSeveralRepositories: first.entry.marker?.groupID != nil,
            state: present.isEmpty ? .missing : state ?? .unread,
            additions: held.reduce(0) { $0 + $1.additions },
            deletions: held.reduce(0) { $0 + $1.deletions },
            agentFileEdits: onlyAgentFiles ? held.reduce(0) { $0 + ($1.agentFileEdits.count ?? 0) } : nil
        )
    }

    /// A copy an agent added by itself has no mark of Drakkar's to take an id from.
    static func id(ofRow folder: URL) -> String {
        String(SHA256Digest.hex(of: Data(PathKey.normalized(folder).utf8)).prefix(32))
    }

    private func runningSubagents() async -> Set<String> {
        guard let engine = try? engine() else { return [] }
        return await engine.isolated { $0.openTurns.values.reduce(into: []) { $0.formUnion($1.background.running) } }
    }

    private func workFolders() async -> Set<AgentWorkFolders> {
        guard let engine = try? engine() else { return [] }
        return await engine.isolated { Set($0.openTurns.values.map(\.workFolders)) }
    }

    private func busyReasons(of copies: [Copy], running: Set<String>, workFolders: Set<AgentWorkFolders>) async
        -> [URL: [BusyReason]]
    {
        guard !copies.isEmpty else { return [:] }
        var reasons = await occupancy.busyReasons(of: copies.map(\.entry))
        let tabs = Set(places.all().values.map { PathKey.normalized($0.folder) })
        for copy in copies {
            let entry = copy.entry
            let subagent = agents.copyMaker?.subagentCopies?.agentID(name: entry.marker?.agentName)
            guard
                tabs.contains(PathKey.normalized(entry.worktree.path)) || subagent.map(running.contains) == true
                    || copy.project.listed?.works(workFolders, in: entry) == true
            else { continue }
            reasons[entry.worktree.path, default: []].append(.drakkarTab)
        }
        return reasons
    }

    private func works(of copies: [Copy], tips: [String: [BranchRef]]) async -> [URL: CopyWork] {
        await withTaskGroup(of: (URL, CopyWork?).self) { group in
            var waiting = copies.makeIterator()
            func readNext() {
                guard let copy = waiting.next() else { return }
                let refs = tips[copy.project.key] ?? []
                group.addTask { (copy.entry.worktree.path, await self.work(of: copy, refs: refs)) }
            }
            for _ in 0..<Self.gitsAtOnce { readNext() }
            var works: [URL: CopyWork] = [:]
            while let (path, work) = await group.next() {
                works[path] = work
                readNext()
            }
            return works
        }
    }

    private nonisolated func work(of copy: Copy, refs: [BranchRef]) async -> CopyWork? {
        let entries = copy.project.listed?.entries ?? []
        guard let base = WorkspaceDeleter.copyBase(of: copy.entry, in: entries, root: copy.project.root)?.ref else {
            return nil
        }
        let folder = copy.entry.worktree.path
        let nested = copy.project.listed.map { WorkspaceMerger.nested(in: $0, of: folder) } ?? []
        do {
            let status = try await git.status(in: folder).excluding(nested: nested)
            let lines = try await git.numstat(.sinceMergeBase(base: base), paths: [], in: folder)
            var work = CopyWork(
                uncommitted: status.changes.count,
                agentFileEdits: await AgentFileEdits.uncarried(at: folder, in: agentFiles),
                additions: lines.reduce(0) { $0 + ($1.additions ?? 0) },
                deletions: lines.reduce(0) { $0 + ($1.deletions ?? 0) }
            )
            if let head = status.head {
                let target = ParentHold.commit(of: base, refs: refs) ?? base
                let hold = try await hold(of: head, in: target, root: copy.project.root)
                work.commitsAhead = hold.missing
                work.changesInParent = hold.missing > 0 && hold.holdsAll
            }
            return work
        } catch {
            log.error("Reading the work of an agent's worktree failed", error: error)
            return nil
        }
    }

    private func hold(of revision: String, in target: String, root: URL) async throws -> ParentHold {
        let tips = Tips(revision: revision, target: target)
        if let known = holds[tips] { return known }
        let hold = try await ParentHold.read(of: revision, in: target, root: root, git: git)
        guard ParentHold.isCommit(target) else { return hold }
        if holds.count >= Self.mostHolds { holds.removeAll() }
        holds[tips] = hold
        return hold
    }
}

extension AgentWorktree.State {
    fileprivate init(_ state: AgentCopyState) {
        self =
            switch state {
            case .working: .working
            case .abandoned: .abandoned
            case .unmerged: .unmerged
            case .noAgentRunning: .noAgentRunning
            case .merged: .merged
            case .clean: .clean
            }
    }
}

extension ToolProject {
    var agentWorktrees: [ToolWorkspace] {
        others.compactMap { other in
            if case .agent = other.entry?.kind { return other }
            guard let entry = shownAsCopies[other.key] else { return nil }
            var copy = other
            copy.entry = entry
            return copy
        }
    }
}
