import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The flows as the app sees them, and the one place that changes them.
///
/// Flows come from `FlowStore` (the files in `flows/`, edits by hand included); which flow a project
/// follows is `ProjectPreferences.flow` (`nil` for the default), the default is `Settings.defaultFlow`.
/// A slug that names no flow falls back: a project's to the default, the default to `Default`, then
/// to the first flow. Every change of the flows or of that mapping sends the flows to the hosts, whose
/// checks, Always rules and plugins read them (``FlowsStore/followHosts()``), and has this Mac's host link the
/// plugin folders of the projects of this Mac (`flows.plugins`) in the background.
@Observable
package final class FlowsStore {
    /// Every flow, sorted by name.
    package private(set) var flows: [Flow] = []
    /// Flow files that could not be read; their flows keep the last good version.
    package private(set) var issues: [FlowIssue] = []
    /// Lines that wait for the user's Allow and do not work until then: those an agent added, and those that run
    /// something the user has not allowed.
    package private(set) var awaitingApproval: Set<FlowLineRef> = []
    /// Who wrote a waiting line's current text, a ``FlowChange/mark``; see ``waitReason(of:in:)``.
    package private(set) var changedBy: [FlowLineRef: String] = [:]
    /// The agents' changes that wait for the user's Allow, by the line they change.
    package private(set) var requests: [FlowLineRef: FlowRequest] = [:]
    /// True once the flows are read.
    package private(set) var isLoaded = false
    /// Bumped when a project's flow changes: the mapping lives in the app's project preferences,
    /// which are not observed, so readers of it observe this instead.
    private var mappingRevision = 0
    /// Plugins imported into flows, by folder name.
    package internal(set) var importedPlugins: [ImportedFlowPlugin] = []
    /// Plugins imported on this Mac whose copy can't be read, so their lines say why.
    package internal(set) var unreadablePlugins: [UnreadableFlowPlugin] = []
    /// The changes agents made through the flow tools that Undo can revert, oldest first, each for
    /// ``undoWindow``.
    @ObservationIgnored var agentChanges: [AgentFlowChange] = []
    /// The deletions made on Settings › Flows whose Undo still works.
    @ObservationIgnored package let deletions = FlowDeletions()

    @ObservationIgnored weak var app: (any FlowsApp)?
    /// How the default agent runs flows: the words the page uses where no agent is known, and the name of
    /// the flow's own plugin.
    @ObservationIgnored package let dialect: any FlowDialect
    /// The words no flow name may start with: those every agent reserves in its plugins.
    @ObservationIgnored package let reservedNames: [String]
    /// What every agent runs by itself as it loads a skill's text, which approvals ask Allow for.
    @ObservationIgnored package let loading: any FlowLoadCommands
    @ObservationIgnored private let store: (any FlowStore)?
    @ObservationIgnored private let plugins: (any FlowPlugins)?
    @ObservationIgnored let imports: (any FlowPluginImports)?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored var syncing: Task<Void, Never>?
    @ObservationIgnored private var needsSync = false
    /// Projects asked about this run that may be neither open nor on Welcome, by normalized path.
    @ObservationIgnored private var askedRoots: [String: URL] = [:]
    /// Normalized roots of the projects whose plugin folder points at their flow.
    @ObservationIgnored private var linkedRoots: Set<String> = []
    /// The hosts that keep a copy of the flows (``followHosts()``).
    @ObservationIgnored var hosts: [FlowsHost: FollowedFlowsHost] = [:]
    /// The proposals of the hosts' agents applied this run, so one a host tells again is not applied twice.
    @ObservationIgnored var takenProposals: Set<UUID> = []

    private static let log = DrakkarLog(.flows)

    /// Creates the store; nothing is read until ``start()``.
    ///
    /// - Parameters:
    ///   - store: The flows on disk; `nil` leaves the store empty and every change refused.
    ///   - plugins: Where this Mac's host builds the plugins; `nil` gives projects no plugin folder.
    ///   - imports: Imported plugins, the agent's home folder and Export; `nil` offers none.
    ///   - dialect: How the default agent runs flows.
    ///   - reservedNames: The words no flow name may start with; `nil` takes those of `dialect`.
    ///   - loading: What every agent runs by itself as it loads a skill's text; `nil` takes what
    ///     `dialect` reads.
    init(
        store: (any FlowStore)?,
        plugins: (any FlowPlugins)?,
        imports: (any FlowPluginImports)? = nil,
        dialect: any FlowDialect,
        reservedNames: [String]? = nil,
        loading: (any FlowLoadCommands)? = nil
    ) {
        self.dialect = dialect
        self.reservedNames = reservedNames ?? dialect.reservedNames
        self.loading = loading ?? dialect
        self.store = store
        self.plugins = plugins
        self.imports = imports
        deletions.flows = self
    }

    // MARK: - Reading

    /// The flow with `slug`.
    package func flow(_ slug: String) -> Flow? {
        flows.first { $0.slug == slug }
    }

    /// The flow projects follow unless they name another: `Settings.defaultFlow`, else `Default`,
    /// else the first flow.
    package var defaultFlow: Flow? {
        app.flatMap { flow($0.settings.defaultFlow) } ?? flow(Flow.firstSlug) ?? flows.first
    }

    /// The slug the project at `root` names, `nil` when it follows the default flow.
    ///
    /// The slug may name no flow (one deleted by hand): ``flow(forProject:)`` falls back to the default.
    package func assignedFlow(forProject root: URL) -> String? {
        _ = mappingRevision
        return app?.preferencesOfFlows.preferences(for: root).flow
    }

    /// The flow the agent follows in the project at `root`.
    package func flow(forProject root: URL) -> Flow? {
        assignedFlow(forProject: root).flatMap(flow(_:)) ?? defaultFlow
    }

    /// Whether line `id` of `flow` waits for the user's Allow.
    package func isAwaitingApproval(_ id: String, in flow: String) -> Bool {
        awaitingApproval.contains(FlowLineRef(flow: flow, line: id))
    }

    package func request(about id: String, in flow: String) -> FlowRequest? {
        requests[FlowLineRef(flow: flow, line: id)]
    }

    /// Why line `id` of `flow` waits for Allow, as the page words it.
    ///
    /// Without a remembered change, a skill or "when the task fits" rule waits because it runs a
    /// command, or only a script (a line written before Drakkar asked Allow for those, or Drakkar not
    /// running when it was edited); any other line was changed outside Drakkar.
    package func waitReason(of id: String, in flow: String) -> FlowWaitReason {
        switch changedBy[FlowLineRef(flow: flow, line: id)].flatMap(FlowChange.init(mark:)) {
        case .agent(let agent): return .added(agent)
        case .imported: return .imported
        case .outside: return .outside
        case nil:
            guard let line = self.flow(flow)?.line(id), !line.runsByItself(loading: loading).isEmpty else {
                return .outside
            }
            return line.runsLoadCommand(loading: loading) ? .runsCommand : .runsScript
        }
    }

    // MARK: - Changing

    /// Makes the project at `root` follow `slug`, or the default flow for `nil`.
    package func setFlow(_ slug: String?, forProject root: URL) {
        guard let app else { return }
        var preferences = app.preferencesOfFlows.preferences(for: root)
        guard preferences.flow != slug else { return }
        preferences.flow = slug
        app.preferencesOfFlows.remember(preferences)
        mappingRevision += 1
        scheduleSync()
    }

    /// Makes `slug` the flow of every project that names none.
    package func setDefaultFlow(_ slug: String) async {
        guard let app, app.settings.defaultFlow != slug else { return }
        var settings = app.settings
        settings.defaultFlow = slug
        await app.settingsOfFlows.save(settings)
        scheduleSync()
    }

    /// Writes `line` into `flow`, adding it at the end when it is new.
    ///
    /// - Parameters:
    ///   - line: The line to save.
    ///   - flow: The flow's slug.
    ///   - approvedByUser: True only for a save made in Drakkar's own interface: a line that runs
    ///     something may then run as saved; any other save leaves a changed command waiting for Allow.
    ///   - author: An agent's tool call or an import, named while the line waits for Allow.
    /// - Throws: `FlowStoreError`.
    package func saveLine(
        _ line: FlowLine,
        in flow: String,
        approvedByUser: Bool,
        changedBy author: FlowChange? = nil
    ) async throws(FlowStoreError) {
        try await files(flow).saveLine(line, in: flow, approvedByUser: approvedByUser, changedBy: author)
        await reload()
    }

    /// Removes line `id` from `flow`; its last text stays in the history.
    ///
    /// - Returns: What ``restoreLine(_:)`` brings back.
    /// - Throws: `FlowStoreError`.
    @discardableResult
    package func deleteLine(_ id: String, in flow: String) async throws(FlowStoreError) -> FlowRemovedLine {
        let removed = try await files(flow).deleteLine(id, in: flow)
        await reload()
        return removed
    }

    /// The user's Undo of a deleted line: it comes back at its place, a skill with its whole folder,
    /// allowed as Revert allows (``FlowsPage/revertApproves(_:replacing:inFlow:wasWaiting:loading:)``),
    /// so a line that waited for Allow still waits.
    ///
    /// - Throws: `FlowStoreError`; `changedSince` when the flow has a line with its id again.
    package func restoreLine(_ removed: FlowRemovedLine) async throws(FlowStoreError) {
        let approves =
            removed.line.map {
                FlowsPage.revertApproves(
                    $0,
                    replacing: nil,
                    inFlow: removed.flow,
                    wasWaiting: removed.wasWaiting,
                    loading: loading
                )
            } ?? false
        try await files(removed.flow).restoreLine(removed, approvedByUser: approves)
        await reload()
    }

    /// Writes `set` into `flow`, adding it at the end when it is new.
    ///
    /// - Parameters:
    ///   - set: The set; its id stays when it is renamed.
    ///   - flow: The flow's slug.
    ///   - author: An agent's tool call; `nil` for the user. A line an agent's change makes work waits
    ///     for the user's Allow again.
    /// - Throws: `FlowStoreError`.
    package func saveSet(_ set: FlowSet, in flow: String, changedBy author: FlowChange? = nil)
        async throws(FlowStoreError)
    {
        try await files(flow).saveSet(set, in: flow, changedBy: author)
        await reload()
    }

    /// Removes set `id` from `flow`, with its lines or, for `keepLines`, leaving them out of any set
    /// (the lines of a set that is off are turned off).
    ///
    /// - Returns: What ``restoreSet(_:)`` brings back.
    /// - Throws: `FlowStoreError`.
    @discardableResult
    package func deleteSet(_ id: String, in flow: String, keepLines: Bool) async throws(FlowStoreError)
        -> FlowRemovedSet
    {
        let removed = try await files(flow).deleteSet(id, in: flow, keepLines: keepLines)
        await reload()
        return removed
    }

    /// The user's Undo of a deleted set: it comes back at its place with the lines it left, each
    /// switched as it was.
    ///
    /// - Throws: `FlowStoreError`; `changedSince` when the flow has a set with its id again.
    package func restoreSet(_ removed: FlowRemovedSet) async throws(FlowStoreError) {
        try await files(removed.flow).restoreSet(removed)
        await reload()
    }

    // MARK: - Skill files

    /// Writes `data` over the file `path` of skill `shown`, the user's save in the page.
    ///
    /// Allows what the skill then runs only if, just before, it ran what `shown` runs and did not
    /// wait for Allow; otherwise it waits, changed outside Drakkar.
    ///
    /// - Parameters:
    ///   - path: The file's path in the skill folder.
    ///   - data: Its new bytes.
    ///   - shown: The skill as the page showed it.
    ///   - flow: The flow's slug.
    ///   - approvedByUser: `false` for a version brought back from History, which runs only if that
    ///     exact skill was allowed before.
    /// - Throws: `FlowStoreError`; `noSuchLine` when the skill folder is gone.
    package func saveSkillFile(
        _ path: String,
        data: Data,
        of shown: FlowLine,
        in flow: String,
        approvedByUser: Bool = true
    ) async throws(FlowStoreError) {
        try await files(flow).saveSkillFile(path, data: data, of: shown, in: flow, approvedByUser: approvedByUser)
        await reload()
    }

    /// Adds the file `path` to skill `shown`, allowed as ``saveSkillFile(_:data:of:in:approvedByUser:)`` allows.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func createSkillFile(_ path: String, data: Data = Data(), of shown: FlowLine, in flow: String)
        async throws(FlowStoreError)
    {
        try await files(flow).createSkillFile(path, data: data, of: shown, in: flow)
        await reload()
    }

    /// Renames the file `path` of skill `shown`, allowed as ``saveSkillFile(_:data:of:in:approvedByUser:)`` allows.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`.
    package func renameSkillFile(_ path: String, to newPath: String, of shown: FlowLine, in flow: String)
        async throws(FlowStoreError)
    {
        try await files(flow).renameSkillFile(path, to: newPath, of: shown, in: flow)
        await reload()
    }

    /// Moves the file `path` of skill `shown` to the Trash, allowed as
    /// ``saveSkillFile(_:data:of:in:approvedByUser:)`` allows.
    ///
    /// - Returns: What ``restoreSkillFile(_:of:)`` brings back.
    /// - Throws: `FlowStoreError`; `writeFailed` when the Trash refuses it.
    @discardableResult
    package func deleteSkillFile(_ path: String, of shown: FlowLine, in flow: String) async throws(FlowStoreError)
        -> FlowTrashedFile
    {
        let trashed = try await files(flow).deleteSkillFile(path, of: shown, in: flow)
        await reload()
        return trashed
    }

    /// The user's Undo of a deleted file: it comes back from the Trash into skill `shown`.
    ///
    /// - Throws: `FlowStoreError`; `fileTaken`, `changedSince` when the Trash no longer holds it.
    package func restoreSkillFile(_ trashed: FlowTrashedFile, of shown: FlowLine) async throws(FlowStoreError) {
        try await files(trashed.flow).restoreSkillFile(trashed, of: shown)
        await reload()
    }

    /// Earlier versions of the file `path` of skill `id` in `flow`, newest first.
    package func history(ofFile path: String, line id: String, in flow: String) async -> [FlowFileHistoryEntry] {
        (await store?.history(ofFile: path, line: id, in: flow) ?? []).map(FlowsPage.fileEntry)
    }

    /// Allows line `id` of `flow` to run, the user's Allow, if it still runs what `shown` runs.
    ///
    /// - Parameters:
    ///   - id: The line.
    ///   - flow: The flow's slug.
    ///   - shown: The line as the page or the notice showed it.
    /// - Throws: `FlowStoreError`; `changedSince` when the command changed after it was shown.
    package func approveLine(_ id: String, in flow: String, as shown: FlowLine) async throws(FlowStoreError) {
        try await files(flow).approveLine(id, in: flow, as: shown)
        await reload()
    }

    func ask(_ request: FlowRequest) async throws(FlowStoreError) {
        try await files(request.change.flow).ask(request)
        await reload()
    }

    /// Makes the change `shown` asks for, the user's Allow, if it and the line are still as shown.
    ///
    /// - Throws: `FlowStoreError`; `changedSince` when either changed after it was shown.
    package func allow(_ shown: FlowRequest, over line: FlowLine) async throws(FlowStoreError) {
        try await files(shown.change.flow).allowRequest(shown, over: line)
        await reload()
    }

    /// Forgets the request `shown`, if it still waits: the line stays as it is, one the agent added goes.
    ///
    /// - Throws: `FlowStoreError`.
    package func decline(_ shown: FlowRequest) async throws(FlowStoreError) {
        guard requests[shown.change.subject]?.id == shown.id else { return }
        try await files(shown.change.flow).dropRequest(shown.change.line, in: shown.change.flow)
        await reload()
    }

    /// Creates an empty flow.
    ///
    /// - Returns: Its slug.
    /// - Throws: `FlowStoreError`.
    package func createFlow(named name: String) async throws(FlowStoreError) -> String {
        let slug = try await files(name).createFlow(named: name, avoiding: namedSlugs)
        await reload()
        return slug
    }

    /// Renames `flow`; its slug stays, so projects keep following it.
    ///
    /// - Throws: `FlowStoreError`.
    package func renameFlow(_ flow: String, to name: String) async throws(FlowStoreError) {
        try await files(flow).renameFlow(flow, to: name)
        await reload()
    }

    /// Copies `flow` with its lines and approvals under a new name.
    ///
    /// - Returns: The copy's slug.
    /// - Throws: `FlowStoreError`.
    package func duplicateFlow(_ flow: String, named name: String) async throws(FlowStoreError) -> String {
        let slug = try await files(flow).duplicateFlow(flow, named: name, avoiding: namedSlugs)
        await reload()
        return slug
    }

    /// Deletes `flow`; its files go to the history, and the projects that followed it follow the
    /// default flow.
    ///
    /// - Throws: `FlowStoreError`.
    package func deleteFlow(_ flow: String) async throws(FlowStoreError) {
        try await files(flow).deleteFlow(flow)
        for root in app?.preferencesOfFlows.projectRoots(namingFlow: flow) ?? [] {
            setFlow(nil, forProject: root)
        }
        await reload()
    }

    /// Earlier versions of line `id` in `flow`, newest first; none without a flow store.
    package func history(of id: String, in flow: String) async -> [FlowHistoryEntry] {
        (await store?.history(of: id, in: flow) ?? []).map { FlowsPage.entry($0, id: id, reserved: reservedNames) }
    }

    /// Slugs Settings and projects name: a new flow never takes one, so what a project follows
    /// after its flow was deleted by hand does not silently become a flow an agent just made.
    private var namedSlugs: Set<String> {
        app?.preferencesOfFlows.namedFlowSlugs() ?? []
    }

    /// The flow store, or `noSuchFlow` without one: then there are no flows to change.
    private func files(_ flow: String) throws(FlowStoreError) -> any FlowStore {
        guard let store else { throw .noSuchFlow(flow) }
        return store
    }

    private func reload() async {
        guard let store else { return }
        apply(await store.load())
    }

    // MARK: - Agent

    /// The folder of flow plugins of the project at `root`, ready for the agent to load.
    ///
    /// Waits until the folder points at the project's flow.
    ///
    /// - Returns: `nil` without flows, or when the folder could not be written.
    func preparePluginFolder(forProject root: URL) async -> URL? {
        // Nothing watches the copies: one changed in place since its Allow is unlinked before the session loads it.
        await reloadImports()
        // The session's start reads its Always rules from this Mac's host's copy of the flows.
        await sentToThisMac()
        guard let plugins else { return nil }
        let key = PathKey.normalized(root)
        let folder = plugins.projectFolder(forProject: Self.folderURL(key))
        // Every change of flows or of the mapping starts a sync, so with none running a linked
        // folder is current.
        if syncing == nil, linkedRoots.contains(key) {
            return folder
        }
        if askedRoots[key] == nil || !linkedRoots.contains(key) {
            askedRoots[key] = root
            scheduleSync()
        }
        await syncing?.value
        return linkedRoots.contains(key) ? folder : nil
    }

    /// The folder of flow plugins of the project at `root` for a shell pane, without waiting.
    ///
    /// The shim passes it to an agent typed later, once it exists; it is linked in the background.
    func pluginFolder(forProject root: URL) -> URL? {
        guard let plugins, store != nil else { return nil }
        let key = PathKey.normalized(root)
        if askedRoots[key] == nil || !linkedRoots.contains(key) {
            askedRoots[key] = root
            scheduleSync()
        }
        return plugins.projectFolder(forProject: Self.folderURL(key))
    }

    // MARK: - Runnable

    /// `flow` with every line that does not run now turned off: lines waiting for Allow, and lines
    /// that do nothing (``Flow/runnable``), such as those of a set that is off or the "when the role
    /// finishes" line of a role that is off or waiting.
    func runnable(_ flow: Flow) -> Flow {
        FlowsCopy.runnable(flow, awaiting: awaitingApproval)
    }

    /// `flow` with its lines waiting for the user's Allow turned off.
    func withoutWaiting(_ flow: Flow) -> Flow {
        var allowed = flow
        for index in allowed.lines.indices where isAwaitingApproval(allowed.lines[index].id, in: flow.slug) {
            allowed.lines[index].enabled = false
        }
        return allowed
    }

    /// Has this Mac's host build the checks of every flow against the hook server at `endpoint`, whose port is new on
    /// every launch; returns once it did.
    func useHookEndpoint(_ endpoint: HookEndpoint) async {
        await plugins?.useHookEndpoint(endpoint)
        scheduleSync()
    }

    // MARK: - Start and sync

    /// Reads the flows and follows their changes.
    func start() async {
        guard let store, listening == nil else { return }
        apply(await store.load())
        if let imports {
            let read = await imports.imported()
            importedPlugins = read.readable
            unreadablePlugins = read.unreadable
            await removeUnusedImports()
        }
        isLoaded = true
        followHosts()
        scheduleSync()
        let snapshots = await store.snapshots()
        listening = Task { [weak self] in
            for await snapshot in snapshots {
                self?.apply(snapshot)
            }
        }
    }

    /// Stops following the flows and the hosts.
    func stop() {
        listening?.cancel()
        listening = nil
        stopFollowingHosts()
    }

    /// Sends the flows to the hosts and has this Mac's host link every project of this Mac anew soon; calls made
    /// meanwhile share one pass.
    func scheduleSync() {
        guard isLoaded else { return }
        needsSync = true
        guard syncing == nil else { return }
        syncing = Task { [weak self] in
            await self?.runSyncs()
        }
    }

    private func runSyncs() async {
        while needsSync {
            needsSync = false
            // Only copies as they are on disk now are linked.
            _ = await rereadImports()
            // The hosts read which flow each project follows from the projects' preferences they keep.
            await app?.services.preferences?.flush()
            await sendToHosts()
            guard plugins != nil, let client = app?.machines.thisMac.client else { continue }
            // The host builds the plugins of the copy it was just sent and points each project at the flow its
            // preferences there name; without a flow the project's folder goes, so no agent gets an empty one.
            let keys = Array(rootsToLink().keys)
            do {
                let folders = try await HostFlows(client: client).plugins(roots: keys)
                // Re-check after await: a later change sets `needsSync` and the loop goes again.
                linkedRoots = Set(keys.filter { (folders[$0] ?? nil) != nil })
            } catch {
                Self.log.error("This Mac's host did not link the plugins", error: error)
                linkedRoots = []
            }
        }
        syncing = nil
    }

    /// Every project Drakkar knows this run, by normalized path.
    private func rootsToLink() -> [String: URL] {
        var roots = askedRoots
        let known = app?.knownProjectsList.all.map(\.root) ?? []
        let open = app?.windowsApp.projects.map(\.project.root) ?? []
        for root in known + open {
            roots[PathKey.normalized(root)] = root
        }
        return roots
    }

    private static func folderURL(_ key: String) -> URL {
        URL(filePath: key, directoryHint: .isDirectory)
    }

    private func apply(_ snapshot: FlowSnapshot) {
        var changed = snapshot.flows != flows
        if changed { flows = snapshot.flows }
        if snapshot.issues != issues { issues = snapshot.issues }
        if snapshot.changedBy != changedBy { changedBy = snapshot.changedBy }
        if snapshot.requests != requests {
            requests = snapshot.requests
            changed = true
        }
        if snapshot.awaitingApproval != awaitingApproval {
            awaitingApproval = snapshot.awaitingApproval
            // An Allow adds the line's hook to the plugin, a changed command takes it out.
            changed = true
        }
        if changed { scheduleSync() }
    }
}

extension FlowsStore: AgentRequestPlace {
    func waits(_ id: UUID, about line: FlowLineRef) -> Bool { requests[line]?.id == id }

    /// - Throws: `FlowStoreError`; `changedSince` when another request took its place, or the line it added changed.
    func allow(_ id: UUID, about line: FlowLineRef) async throws {
        guard let request = requests[line], request.id == id, let current = flow(line.flow)?.line(line.line) else {
            throw FlowStoreError.changedSince(flow: line.flow, line: line.line)
        }
        let shown: FlowLine = if case .add(let added) = request.change.kind { added } else { current }
        try await allow(request, over: shown)
    }

    func decline(_ id: UUID, about line: FlowLineRef) async throws {
        guard let request = requests[line], request.id == id else { throw AgentRequestGone() }
        try await decline(request)
    }

    package func requestText(_ change: FlowLineChange, over line: FlowLine) -> AgentRequestText {
        AgentRequestText(change.verb(over: line), FlowChangeText.noun(of: change.proposed(over: line) ?? line))
    }
}
