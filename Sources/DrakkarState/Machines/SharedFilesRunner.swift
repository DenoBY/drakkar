import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

/// A machine a project lives on, whose copy of the shared lines Drakkar keeps the same as the others'.
package struct SharedFilesMachine {
    /// Tells the machine's baselines apart: its host id.
    package var id: String
    /// `This Mac` or the server's name.
    package var name: String
    package var isThisMac: Bool
    /// The project's store there.
    package var store: ProjectStore
    // swiftlint:disable:previous whole_store_carried - carries the project's store on a machine
    /// Whether its host answers now.
    package var isReachable: Bool

    package init(id: String, name: String, isThisMac: Bool, store: ProjectStore, isReachable: Bool = true) {
        self.id = id
        self.name = name
        self.isThisMac = isThisMac
        self.store = store
        self.isReachable = isReachable
    }

    /// The machine as a sentence names it: `this Mac`, `HardBox`.
    package var inSentence: String { isThisMac ? "this Mac" : name }
}

/// One machine's version of a shared line in a conflict, as Choose offers it.
package struct SharedFilesSide: Sendable, Hashable {
    /// The machine (``SharedFilesMachine/id``).
    package var machine: String
    /// The machine as a sentence names it.
    package var name: String
    /// When its newest file of the line changed; `nil` when its host does not tell, or it has none.
    package var modified: Date?
}

/// Where a shared line stands across the project's machines.
package struct SharedLineStatus: Sendable, Hashable {
    package enum State: Sendable, Hashable {
        /// The same on every machine that answers.
        case inStep
        /// Its files go to these machines now, by name.
        case syncing([String])
        /// Changed on these machines since they were last in step: the user chooses whose version stays.
        case conflict([SharedFilesSide])
        /// The last sync to these machines failed; the next change or connection tries again.
        case failed([String])
    }

    package var state: State = .inStep
    /// The machines that do not answer and may lack the latest version, by name: they get it when they are back.
    package var offline: [String] = []

    package init(state: State = .inStep, offline: [String] = []) {
        self.state = state
        self.offline = offline
    }
}

/// A shared line two machines or more changed while out of touch, for the bell and the notice.
package struct SharedFilesConflict: Sendable, Hashable, Identifiable {
    /// The root of the project's store whose settings hold the line.
    package var project: URL
    package var projectName: String
    /// The line as the list shows it: `docs/`.
    package var line: String
    /// The machines that changed it, as a sentence names them.
    package var machines: [String]

    /// One per line, whether the list names it with its `/` or not.
    package var id: String { "shared-files:\(PathKey.normalized(project)):\(WorkspaceCopyList.normalizedPath(line))" }

    /// `docs/ changed on this Mac and HardBox`.
    package var title: String {
        "\(line) changed on \(SharedFilesRunner.sentence(machines))"
    }

    package var detail: String { "Choose whose version every machine keeps." }
}

/// Keeps the files of the lines every machine of a project shares (``SharedCopyList``) the same on each machine.
///
/// A change on one goes to the others by itself, a machine that was away gets what changed when it is back, a file
/// deleted on one goes to the Trash on the others. A line changed on several machines while they were out of touch
/// waits for the user to choose whose version stays (``choose(_:of:on:)``), with a notice and the bell red meanwhile.
///
/// It runs from this Mac, the hub, over each machine's host: when a file of a shared line changes on any machine (the
/// watch of its place), when a machine answers again, and when the shared lines change. Each project has one pass at
/// a time; changes close together go as one, ``debounce`` after the last. What a machine held when last in step is
/// its baseline (``SharedFilesSync``), kept in the preferences of the project's tab.
@MainActor
@Observable
package final class SharedFilesRunner {
    @ObservationIgnored weak var app: (any SharedFilesApp)?
    /// The machines of a project whose places do not tell them, by the root of its tab, as the scenarios stand
    /// checkouts on this Mac in for servers.
    @ObservationIgnored package var standIns: [String: [SharedFilesMachine]] = [:]
    /// Where each shared line stands, by the root of its project's tab, then by the line's normalized path.
    package private(set) var statuses: [String: [String: SharedLineStatus]] = [:]
    /// The lines changed on several machines, waiting for the user, by ``SharedFilesConflict/id``.
    package private(set) var conflicts: [String: SharedFilesConflict] = [:]
    @ObservationIgnored private var lanes: [String: Lane] = [:]
    /// The machine whose version the user chose for a line, by the root of its project's tab, then by the line.
    @ObservationIgnored private var chosen: [String: [String: String]] = [:]
    /// How long a change waits for the next before its pass starts.
    @ObservationIgnored package var debounce: Duration
    @ObservationIgnored private let now: @Sendable () -> Date

    private struct Lane {
        var waiting: Task<Void, Never>?
        var running: Task<Void, Never>?
        /// The lines the next pass looks at; `nil` for all of them.
        var lines: Set<String>? = []
        var isWanted = false
    }

    private static let log = DrakkarLog(.workspaces)

    /// - Parameters:
    ///   - debounce: How long a change waits for the next before its pass starts.
    ///   - now: The wall clock, for the baselines.
    package init(debounce: Duration = .seconds(1), now: @escaping @Sendable () -> Date = { Date() }) {
        self.debounce = debounce
        self.now = now
    }

    // MARK: - What starts a pass

    /// Files changed in the checkout of `store`: the lines whose files `events` touch are looked at on every machine
    /// of its project; all of them for an empty batch or one that lost events.
    package func filesChanged(in store: ProjectStore, _ events: [FileEvent] = []) {
        for tab in tabs(holding: store) {
            // FSEvents spells `/private/var/…` where the project may say `/var/…`.
            let root = WorktreeEventFilter.spellings(of: store.project.root)
            let lines = Self.lines(of: tab.settings.snapshot().shared)
            let touched: Set<String>? =
                events.isEmpty || events.contains { $0.flags.contains(.mustRescan) }
                ? nil
                : Set(
                    lines.filter { line in
                        events.contains { event in Self.touches(event.path, line: line, root: root) }
                    }
                    .map(\.key)
                )
            if touched?.isEmpty == true { continue }
            schedule(tab, lines: touched)
        }
    }

    /// The shared lines of the project of `store` changed: every line is looked at.
    package func settingsChanged(of store: ProjectStore) {
        for tab in tabs(holding: store) { schedule(tab, lines: nil) }
    }

    /// A machine answers or stops answering: every open project looks at its lines.
    package func reachChanged() {
        for tab in app?.windowsApp.projects ?? [] where tab.places.home == nil && tab.owner == nil {
            schedule(tab, lines: nil)
        }
        for root in standIns.keys {
            if let tab = standIns[root]?.first?.store { schedule(tab, lines: nil) }
        }
    }

    /// Choose: the version of `machine` (``SharedFilesMachine/id``) of the shared line `line` goes to the other
    /// machines of the project of `tab`; what they hold of it goes to the Trash there.
    package func choose(_ line: String, of tab: ProjectStore, on machine: String) {
        let key = Self.key(of: tab)
        chosen[key, default: [:]][WorkspaceCopyList.normalizedPath(line)] = machine
        schedule(tab, lines: [WorkspaceCopyList.normalizedPath(line)])
    }

    /// The machine `store` stands for among the machines of the project of `tab`, by ``SharedFilesMachine/id``.
    package func machineID(of store: ProjectStore, in tab: ProjectStore) -> String? {
        machines(of: tab).first { $0.store === store }?.id
    }

    /// Where the shared line `line` of the project of `tab` stands.
    package func status(of line: String, in tab: ProjectStore) -> SharedLineStatus {
        statuses[Self.key(of: tab)]?[WorkspaceCopyList.normalizedPath(line)] ?? SharedLineStatus()
    }

    /// True while no pass waits or runs.
    package var isIdle: Bool {
        lanes.values.allSatisfy { $0.waiting == nil && $0.running == nil }
    }

    /// The tabs whose machines include `store`.
    private func tabs(holding store: ProjectStore) -> [ProjectStore] {
        var tabs: [ProjectStore] = []
        for machines in standIns.values where machines.contains(where: { $0.store === store }) {
            if let first = machines.first?.store { tabs.append(first) }
        }
        let tab = store.tabStore
        if tab.owner == nil, standIns[Self.key(of: tab)] == nil, !tabs.contains(where: { $0 === tab }) {
            tabs.append(tab)
        }
        return tabs
    }

    /// The machines of the project `store` stands in, this Mac first; one or none for a project on this machine only.
    package func machines(holding store: ProjectStore) -> [SharedFilesMachine] {
        tabs(holding: store).first.map(machines(of:)) ?? []
    }

    /// The machines of the project of `tab`, this Mac first: its stand-ins, else its places.
    package func machines(of tab: ProjectStore) -> [SharedFilesMachine] {
        if let standIns = standIns[Self.key(of: tab)] { return standIns }
        guard let app else { return [] }
        return tab.placeGroup.compactMap { place in
            let id = place.place.hostId
            guard place.isServerPlace else {
                return SharedFilesMachine(id: id.rawValue, name: "This Mac", isThisMac: true, store: place)
            }
            guard let name = app.machines.serverName(of: id) else { return nil }
            return SharedFilesMachine(
                id: id.rawValue,
                name: name,
                isThisMac: false,
                store: place,
                isReachable: app.machines.reached[name]?.hostId == id
            )
        }
    }

    // MARK: - Running

    private func schedule(_ tab: ProjectStore, lines: Set<String>?) {
        let key = Self.key(of: tab)
        var lane = lanes[key] ?? Lane()
        lane.lines = lane.lines.flatMap { held in lines.map { held.union($0) } }
        lane.isWanted = true
        guard lane.running == nil else {
            lanes[key] = lane
            return
        }
        lane.waiting?.cancel()
        lane.waiting = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.run(key, tab: tab)
        }
        lanes[key] = lane
    }

    private func run(_ key: String, tab: ProjectStore) {
        guard var lane = lanes[key], lane.running == nil else { return }
        let lines = lane.lines
        lane.lines = []
        lane.isWanted = false
        lane.waiting = nil
        lane.running = Task { [weak self, weak tab] in
            if let tab { await self?.pass(tab, lines: lines) }
            self?.ran(key, tab: tab)
        }
        lanes[key] = lane
    }

    private func ran(_ key: String, tab: ProjectStore?) {
        guard var lane = lanes[key] else { return }
        lane.running = nil
        lanes[key] = lane
        if lane.isWanted, let tab {
            // Changes that came meanwhile, its own writes among them, go in the next pass.
            let lines = lane.lines
            lanes[key]?.lines = []
            schedule(tab, lines: lines)
        } else if !lane.isWanted {
            lanes[key] = nil
        }
    }

    /// Looks at the shared lines `only` of the project of `tab` on every machine, all of them for `nil`.
    private func pass(_ tab: ProjectStore, lines only: Set<String>?) async {
        let key = Self.key(of: tab)
        let machines = machines(of: tab)
        let lines = Self.lines(of: tab.settings.snapshot().shared)
        let kept = Set(lines.map(\.key))
        forgetLines(of: tab, keeping: kept)
        guard machines.count > 1 else {
            statuses[key] = nil
            return
        }
        for line in lines where only?.contains(line.key) ?? true {
            await sync(line, of: tab, machines: machines)
        }
    }

    /// Brings `line` in step on the machines that answer, or says why it waits.
    private func sync(_ line: SharedLine, of tab: ProjectStore, machines: [SharedFilesMachine]) async {
        let key = Self.key(of: tab)
        let current = await Self.readAll(line, on: machines)
        // Re-check after await: the line may have stopped being shared meanwhile.
        guard Self.lines(of: tab.settings.snapshot().shared).contains(where: { $0.key == line.key }) else { return }
        var baselines = baselines(of: line.key, in: tab)
        let chosenOne = chosen[key]?[line.key]
        let step = SharedFilesSync.step(
            current: current.mapValues(\.version),
            baselines: baselines,
            chosen: chosenOne,
            order: machines.map(\.id)
        )
        let stamp = Int64((now().timeIntervalSince1970 * 1000).rounded())
        var state = SharedLineStatus.State.inStep
        var shown = line.title
        switch step {
        case .inStep(let version):
            for id in current.keys where baselines[id]?.version != version {
                baselines[id] = SharedFilesBaseline(version: version, at: stamp)
            }
            chosen[key]?[line.key] = nil
        case .conflict(let ids):
            // A folder is named with its `/`, as the list shows it.
            let isFolder = current.values.contains { read in
                read.files.contains { PathKey.isStrictlyInside($0.path, line.key) }
            }
            if isFolder, !line.title.hasSuffix("/") { shown = line.key + "/" }
            state = .conflict(Self.sides(ids, of: machines, current: current))
        case .send(let source, let targets):
            guard let from = machines.first(where: { $0.id == source }), let read = current[source] else { break }
            setStatus(SharedLineStatus(state: .syncing(targets.compactMap(name(in: machines)))), of: line, in: tab)
            let ends = targets.compactMap { id in
                machines.first { $0.id == id }.flatMap { target in current[id].map { (target, $0) } }
            }
            let reached = await send(line, of: tab, from: (from, read), to: ends, replacing: chosenOne != nil)
            for id in reached + [source] where baselines[id]?.version != read.version {
                baselines[id] = SharedFilesBaseline(version: read.version, at: stamp)
            }
            let failed = ends.map(\.0).filter { !reached.contains($0.id) }.map(\.name)
            if failed.isEmpty { chosen[key]?[line.key] = nil } else { state = .failed(failed) }
        }
        // Re-check after await: the entry may have changed while the files went.
        tab.updatePreferences { entry in
            if entry.sharedFilesBaselines?[line.key] != baselines {
                entry.sharedFilesBaselines = (entry.sharedFilesBaselines ?? [:]).merging([line.key: baselines]) { $1 }
            }
        }
        var named = line
        named.title = shown
        setStatus(Self.status(state, of: machines, current: current, baselines: baselines), of: named, in: tab)
    }

    /// Where a line stands after a pass that came to `state`: the machines away that may lack the latest version,
    /// and those that answer yet could not tell what they hold, such as a line past what a send takes.
    private static func status(
        _ state: SharedLineStatus.State,
        of machines: [SharedFilesMachine],
        current: [String: Read],
        baselines: [String: SharedFilesBaseline]
    ) -> SharedLineStatus {
        let agreed = baselines.values.max { $0.at < $1.at }?.version
        let offline = machines.filter { machine in
            !machine.isReachable && (agreed == nil || baselines[machine.id]?.version != agreed)
        }
        // Not in step: the next change or connection tries again.
        let unread = machines.filter { $0.isReachable && current[$0.id] == nil }.map(\.name)
        let shown = state == .inStep && !unread.isEmpty ? .failed(unread) : state
        return SharedLineStatus(state: shown, offline: offline.map(\.name))
    }

    /// Sends what `from` holds of `line` to each of `targets`, one after another, each shown as a background activity
    /// while it goes.
    ///
    /// - Returns: The machines it reached, by ``SharedFilesMachine/id``.
    private func send(
        _ line: SharedLine,
        of tab: ProjectStore,
        from: (machine: SharedFilesMachine, read: Read),
        to targets: [(SharedFilesMachine, Read)],
        replacing: Bool
    ) async -> [String] {
        var reached: [String] = []
        for (target, theirs) in targets {
            let plan = FileSendPlan(sending: from.read.files, over: theirs.files)
            let changed =
                plan.added.count + plan.replaced.count
                + SharedFilesSync.leftOver(on: theirs.version, by: from.read.version).count
            let activity = app?.activities.begin(
                "Syncing \(line.title) to \(target.isThisMac ? "this Mac" : target.name)",
                on: target.isThisMac ? .thisMac : .server(target.name),
                place: tab.project.name,
                detail: "\(plural(changed, "file")) changed on \(from.machine.inSentence)",
                by: .automatic,
                afterQuit: .catchesUpOnLaunch
            )
            let went = await Self.send(line, from: from, to: (target, theirs), replacing: replacing)
            activity?.end()
            if went { reached.append(target.id) }
        }
        return reached
    }

    /// Returns what each machine of `machines` that answers holds of `line`, by ``SharedFilesMachine/id``.
    ///
    /// One that could not tell is left out. Each is read at once: a slow one does not hold the others back.
    private static func readAll(_ line: SharedLine, on machines: [SharedFilesMachine]) async -> [String: Read] {
        let reads = machines.filter(\.isReachable).map { machine in
            (machine, Task { await read(line, on: machine) })
        }
        var current: [String: Read] = [:]
        for (machine, task) in reads {
            if let read = await task.value { current[machine.id] = read }
        }
        return current
    }

    /// The versions of a conflict as Choose offers them, in the order of `ids`.
    private static func sides(
        _ ids: [String],
        of machines: [SharedFilesMachine],
        current: [String: Read]
    ) -> [SharedFilesSide] {
        ids.compactMap { id in
            machines.first { $0.id == id }.map { machine in
                SharedFilesSide(machine: id, name: machine.inSentence, modified: current[id]?.modified)
            }
        }
    }

    private func name(in machines: [SharedFilesMachine]) -> (String) -> String? {
        { id in machines.first { $0.id == id }?.name }
    }

    /// Shows where `line` stands, and tells of a conflict once, when it begins.
    private func setStatus(_ status: SharedLineStatus, of line: SharedLine, in tab: ProjectStore) {
        let key = Self.key(of: tab)
        if statuses[key]?[line.key] != status { statuses[key, default: [:]][line.key] = status }
        let conflict = SharedFilesConflict(
            project: tab.project.root,
            projectName: tab.project.name,
            line: line.title,
            machines: { if case .conflict(let sides) = status.state { sides.map(\.name) } else { [] } }()
        )
        if conflict.machines.isEmpty {
            conflicts[conflict.id] = nil
        } else if conflicts[conflict.id] == nil {
            conflicts[conflict.id] = conflict
            app?.sharedFilesNotices.tellSharedFilesConflict(conflict, of: tab)
        } else if conflicts[conflict.id] != conflict {
            conflicts[conflict.id] = conflict
        }
    }

    /// Forgets the baselines, statuses and choices of lines no longer shared.
    private func forgetLines(of tab: ProjectStore, keeping kept: Set<String>) {
        let key = Self.key(of: tab)
        let held = app?.preferencesApp.preferences(for: tab.project.root).sharedFilesBaselines?.keys.map(\.self) ?? []
        let gone = Set(held).subtracting(kept)
        if !gone.isEmpty {
            tab.updatePreferences { entry in
                let kept = entry.sharedFilesBaselines?.filter { !gone.contains($0.key) } ?? [:]
                entry.sharedFilesBaselines = kept.isEmpty ? nil : kept
            }
        }
        for line in (statuses[key] ?? [:]).keys where !kept.contains(line) { statuses[key]?[line] = nil }
        for (id, conflict) in conflicts
        where PathKey.normalized(conflict.project) == PathKey.normalized(tab.project.root)
            && !kept.contains(WorkspaceCopyList.normalizedPath(conflict.line))
        {
            conflicts[id] = nil
        }
        chosen[key] = chosen[key]?.filter { kept.contains($0.key) }
    }

    private func baselines(of line: String, in tab: ProjectStore) -> [String: SharedFilesBaseline] {
        app?.preferencesApp.preferences(for: tab.project.root).sharedFilesBaselines?[line] ?? [:]
    }

    // MARK: - Files

    /// A shared line as the pass looks at it.
    struct SharedLine: Hashable {
        /// The line as the list keeps it.
        var pattern: String
        /// Its normalized path: the key of its baselines.
        var key: String
        /// As the list shows it: a synced folder with its `/`.
        var title: String
    }

    /// What a machine holds of a line.
    private struct Read: Sendable {
        var version: SharedFilesVersion
        var files: [SentFile]
        /// True when git tracks files of the line there: they are left out, and the line is never trashed whole.
        var hasTracked = false

        /// When its newest file changed.
        var modified: Date? {
            files.compactMap(\.modified).max().map { Date(timeIntervalSince1970: Double($0) / 1000) }
        }
    }

    /// The lines of `shared`, `.drakkar/workspace/` among them while it is shared.
    static func lines(of shared: SharedCopyList) -> [SharedLine] {
        var lines = shared.rows.map { row in
            SharedLine(
                pattern: row.path,
                key: WorkspaceCopyList.normalizedPath(row.path),
                title: row.mode == .sync ? WorkspaceCopyList.normalizedPath(row.path) : row.path
            )
        }
        if shared.drakkarFolder {
            let key = WorkspaceCopyList.normalizedPath(DrakkarFolder.workspacePath)
            lines.append(SharedLine(pattern: key, key: key, title: key + "/"))
        }
        return lines
    }

    /// True when the event at `path` touches the files of `line` in the checkout spelt `spellings`.
    private static func touches(_ path: String, line: SharedLine, root spellings: [String]) -> Bool {
        guard let relative = spellings.lazy.compactMap({ PathKey.relative(path, to: $0) }).first, !relative.isEmpty
        else { return false }
        guard WorkspaceCopyList.namesOnePath(line.pattern) else { return true }
        return WorkspaceCopyList.path(relative, isIn: line.key) || WorkspaceCopyList.path(line.key, isIn: relative)
    }

    /// Returns what each of `machines` holds of the line `pattern`, by ``SharedFilesMachine/id``, with when its newest
    /// file changed.
    ///
    /// Share with all machines asks which version stays when they differ. A machine that could not tell is left out.
    package static func versions(of pattern: String, on machines: [SharedFilesMachine]) async
        -> [String: (version: SharedFilesVersion, modified: Date?)]
    {
        let line = SharedLine(pattern: pattern, key: WorkspaceCopyList.normalizedPath(pattern), title: pattern)
        let reads = machines.filter(\.isReachable).map { machine in (machine.id, Task { await read(line, on: machine) })
        }
        var found: [String: (version: SharedFilesVersion, modified: Date?)] = [:]
        for (id, task) in reads {
            if let read = await task.value { found[id] = (read.version, read.modified) }
        }
        return found
    }

    /// Reads what `machine` holds of `line`: the files git does not track, as the copy list only carries those; `nil`
    /// when it could not tell, its checkout missing among the reasons, so a moved folder never reads as files deleted.
    private static func read(_ line: SharedLine, on machine: SharedFilesMachine) async -> Read? {
        guard let client = machine.store.placeClient else { return nil }
        let root = machine.store.project.root
        let files = HostProjectFiles(client: client).serving(project: root)
        guard (try? await files.kind(of: root)) == .folder else { return nil }
        let paths: [String]
        if WorkspaceCopyList.namesOnePath(line.pattern) {
            paths = [line.key]
        } else {
            guard let found = try? await machine.store.settings.copyPatternPaths(line.pattern) else { return nil }
            paths = found
        }
        var sent: [SentFile] = []
        for path in paths {
            do {
                sent += try await files.sendList(path, in: root)
            } catch ProjectFilesError.notFound {
                continue
            } catch {
                log.error("Shared files not read on a machine", error: error, context: machine.name)
                return nil
            }
        }
        var hasTracked = false
        if machine.store.repository.isGit, !sent.isEmpty {
            // Git not answering tells nothing: a tracked file must never travel nor go to the Trash.
            guard let tracked = try? await machine.store.services.git.trackedFiles(under: paths, in: root) else {
                return nil
            }
            let set = Set(tracked)
            hasTracked = sent.contains { set.contains($0.path) }
            sent.removeAll { set.contains($0.path) }
        }
        return Read(version: SharedFilesVersion(sent), files: sent, hasTracked: hasTracked)
    }

    /// Puts what `from` holds of `line` on the machine of `to` in place of what it read there.
    ///
    /// The files `from` lacks go to the Trash there, and so do those it replaces with `replacing`, as after a choice
    /// of the user. A file that changed there since it was read stops the send: the next pass decides again.
    ///
    /// - Returns: False when it failed; the next pass tries again.
    private static func send(
        _ line: SharedLine,
        from: (machine: SharedFilesMachine, read: Read),
        to: (machine: SharedFilesMachine, read: Read),
        replacing: Bool
    ) async -> Bool {
        let (source, read) = from
        let (target, theirs) = to
        guard let fromClient = source.store.placeClient, let toClient = target.store.placeClient else { return false }
        let root = target.store.project.root
        let files = HostProjectFiles(client: toClient).serving(project: root)
        do {
            var plan = FileSendPlan(sending: read.files, over: theirs.files)
            let leftOver = SharedFilesSync.leftOver(on: theirs.version, by: read.version)
            let trashed = leftOver + (replacing ? plan.replaced.map(\.file.path) : [])
            guard try await holds(trashed, of: theirs, in: root, files: files) else { return false }
            // A folder may hold an agent's copy, which the read leaves out: only the files read of it go.
            let isFile = theirs.files.map(\.path) == [line.key]
            if read.version.isEmpty, !theirs.hasTracked, isFile, WorkspaceCopyList.namesOnePath(line.pattern) {
                // Deleted there: the whole file goes to the Trash here, unless it changed since.
                let now = (try? await files.sendList(line.key, in: root)) ?? []
                guard SharedFilesVersion(now) == theirs.version else { return false }
                try await files.trash(root.appending(path: line.key))
                return true
            }
            for path in leftOver { try await files.trash(root.appending(path: path)) }
            if replacing {
                for replacement in plan.replaced {
                    try await files.trash(root.appending(path: replacement.file.path))
                    plan.added.append(replacement.file)
                }
                plan.replaced = []
            }
            try await FileSend(from: fromClient, at: source.store.project.root, to: toClient, at: root).run(plan)
            return true
        } catch {
            log.error("Shared files not sent to a machine", error: error, context: target.name)
            return false
        }
    }

    /// True when the files at `paths` of `root` are still what `theirs` read: none changed since.
    private static func holds(
        _ paths: [String],
        of theirs: Read,
        in root: URL,
        files: HostProjectFiles
    ) async throws -> Bool {
        guard !paths.isEmpty else { return true }
        let read = Dictionary(theirs.files.map { ($0.path, $0.sha256) }, uniquingKeysWith: { first, _ in first })
        let now = try await files.sendFacts(paths, in: root)
        return now.count == paths.count && now.allSatisfy { read[$0.path] == $0.sha256 }
    }

    // MARK: - Words

    /// The key of the project of `tab`: its root.
    package static func key(of tab: ProjectStore) -> String {
        PathKey.standard(tab.project.root)
    }

    /// `this Mac and HardBox`, `this Mac, HardBox and dev-1`.
    package static func sentence(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        return names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + last : last
    }
}

@MainActor
protocol SharedFilesApp: AnyObject {
    var machines: MachineStore { get }
    var activities: ActivityCenter { get }
    var windowsApp: any ProjectWindowsApp { get }
    var preferencesApp: any SavedPreferencesApp { get }
    var sharedFilesNotices: any SharedFilesNotices { get }
}

extension AppStore: SharedFilesApp {
    var sharedFilesNotices: any SharedFilesNotices { appNotices }
}

@MainActor
protocol SharedFilesNotices: AnyObject {
    func tellSharedFilesConflict(_ conflict: SharedFilesConflict, of tab: ProjectStore)
}

extension AppNotices: SharedFilesNotices {}
