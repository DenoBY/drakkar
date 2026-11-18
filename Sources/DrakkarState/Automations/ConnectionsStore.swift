import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation
import os

/// The connections as the app sees them, and the one place that changes them.
///
/// Reads ``ConnectionsConfig`` afresh on every change; values stay in Keychain and never reach this store's state.
/// Without ``AutomationServices`` it stays empty and refuses every change.
@Observable
package final class ConnectionsStore {
    /// How long a deleted connection's values stay in Keychain, for its Undo.
    package static let undoWindow = Notice.actionWindow

    /// Every connection of the file or of what was last allowed, by name, with why the file can't be read.
    package private(set) var snapshot = ConnectionsSnapshot()
    /// How talking to each server last went, by connection; `.connecting` while a check runs.
    package private(set) var statuses: [String: MCPServerStatus] = [:]
    /// The tools each server last listed; they stay while a later check fails.
    package private(set) var tools: [String: [MCPTool]] = [:]
    /// What the user is asked about SSH hosts, by connection.
    package private(set) var hostQuestions: [String: SSHHostQuestion] = [:]
    /// The agent that saved what the file holds, by connection, for those that saved it through Drakkar's tools.
    private(set) var authors: [String: AgentChangeAuthor] = [:]
    /// True while another part of the app asks to show Settings › Connections.
    package private(set) var isPageToShow = false

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let adapters: AgentAdapterSet
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let watcher: any FileWatcher
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    /// The connections a check was started for since the app started, which ``checkOnce(_:)`` leaves alone.
    @ObservationIgnored private var checked: Set<String> = []
    /// Connections deleted whose Undo still works, by name.
    @ObservationIgnored private var deleted: [String: PendingDeletion] = [:]
    /// The one look for values a delete left in Keychain, which never holds up the start.
    @ObservationIgnored private(set) var leftValues: Task<Void, Never>?
    /// What the servers got as of the last read; a read that changes it syncs them.
    @ObservationIgnored private var lastSynced: SyncedPart?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var applied = 0
    /// True once the files were read: until then no connection is known to be missing.
    private var isRead = false

    private struct PendingDeletion {
        var entry: ConnectionEntry
        /// Where it stood in the list, which Undo puts it back in.
        var place: ConnectionListPlace?
        /// Its own binding, which Undo binds it to again.
        var binding: ConnectionBinding
        var forget: Task<Void, Never>
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "connections")

    /// Creates the store; nothing is read until ``start()``.
    init(
        services: AutomationServices?,
        adapters: AgentAdapterSet,
        environment: [String: String],
        watcher: any FileWatcher
    ) {
        self.services = services
        self.adapters = adapters
        self.environment = environment
        self.watcher = watcher
    }

    // MARK: - Reading

    /// The entry named `name`.
    package func entry(named name: String) -> ConnectionEntry? {
        snapshot.entry(named: name)
    }

    /// This Mac's gateway, which calls connections for the agents in panes; `nil` without automations.
    package var gateway: MacConnectionGateway? {
        services?.gateway
    }

    /// The plain secrets the agents of `target` start with, by variable: those bound to it, none of two that clash.
    ///
    /// A value Keychain can't give is left out, with a line in the log; the agent starts without it.
    ///
    /// - Parameter target: The project, by root, or Scratch.
    /// - Returns: The values by variable.
    package func agentEnvironment(for target: ConnectionTarget) async -> [String: String] {
        guard let config = services?.connections else { return [:] }
        let pick = ConnectionEnv.pick(snapshot.envSecrets, for: target, by: ConnectionReach.key)
        var environment: [String: String] = [:]
        for (variable, name) in pick.connections {
            guard let connection = snapshot.entry(named: name)?.allowed else { continue }
            do throws(ConnectionRefusal) {
                if let value = try await config.secrets.select(for: connection).values[connection.shortName] {
                    environment[variable] = value
                }
            } catch {
                Self.log.error("A secret stays out of an agent: \(error.description, privacy: .private)")
            }
        }
        return environment
    }

    /// The plain secrets `automation` turned on in Tools, by variable, as a session that goes on from its run gets them;
    /// none of two that clash, and none bound only to others than its project.
    package func automationEnvironment(of automation: Automation) async -> [String: String] {
        guard let config = services?.connections else { return [:] }
        let reach = ConnectionReach.project(automation.projectPath)
        let pick = ConnectionEnv.pick(names: automation.turnedOnSecrets.filter { snapshot.reaches($0, as: reach) })
        var environment: [String: String] = [:]
        for (variable, name) in pick.connections {
            guard let connection = snapshot.entry(named: name)?.allowed, connection.kind == .secret else { continue }
            do throws(ConnectionRefusal) {
                if let value = try await config.secrets.select(for: connection).values[connection.shortName] {
                    environment[variable] = value
                }
            } catch {
                Self.log.error("A secret stays out of a session: \(error.description, privacy: .private)")
            }
        }
        return environment
    }

    /// The agent whose save makes `entry` wait for Allow; `nil` when anything else changed it.
    package func author(of entry: ConnectionEntry) -> AgentChangeAuthor? {
        entry.change == nil ? nil : authors[entry.name]
    }

    /// The automations with a tool of the connection on, or taking its secret, by their names.
    package func automations(using name: String) -> [String] {
        users(of: name).map(\.name)
    }

    /// The automations that use the connection `name`, each with its folder's slug, which names its machine.
    package func automationUsers(of name: String) -> [(name: String, slug: String)] {
        entries(using: name).compactMap { entry in entry.automation.map { ($0.name, entry.slug) } }
    }

    private func users(of name: String) -> [Automation] {
        entries(using: name).compactMap(\.automation)
    }

    /// The connections `automation` uses, with a tool on or taking its secret, by their names.
    package func connections(usedBy automation: Automation) -> [String] {
        snapshot.entries.map(\.name).filter { Self.uses(automation, $0) }
    }

    private func entries(using name: String) -> [AutomationEntry] {
        (app?.automations.entries ?? []).filter { entry in
            entry.automation.map { Self.uses($0, name) } ?? false
        }
    }

    /// Whether `automation` has a tool of the connection `name` on or takes it as a secret.
    private static func uses(_ automation: Automation, _ name: String) -> Bool {
        let prefix = "\(name)."
        let secret = AutomationToolName.secret(name).name
        return automation.tools.contains { $0.hasPrefix(prefix) || $0 == secret }
    }

    /// Why the automation stands, `nil` while every connection it uses is there.
    ///
    /// It goes by what the connections are now, so it holds across a relaunch and ends when the connection is back or
    /// the automation no longer uses it.
    ///
    /// - Parameter automation: The automation.
    /// - Returns: `connection tracker deleted`, or `primrose.landing is bound to Primrose and Scratch`.
    package func stopReason(of automation: Automation) -> String? {
        guard isRead else { return nil }
        if let missing = missingConnection(of: automation) { return "connection \(missing) deleted" }
        let bound = snapshot.unreachable(tools: automation.tools, projectPath: automation.projectPath)
        return bound.map { "\($0.connection) is bound to \(Self.sentence(bindingNames(of: $0.binding)))" }
    }

    /// The name of the project at `path`, as its tab shows it.
    package func projectName(at path: String) -> String {
        let root = URL(filePath: path, directoryHint: .isDirectory)
        return app?.knownProject(at: root)?.name ?? root.lastPathComponent
    }

    /// Whether an agent or an automation of `reach` reaches the connection `name`.
    package func reaches(_ name: String, as reach: ConnectionReach) -> Bool {
        snapshot.reaches(name, as: reach)
    }

    /// The automations that lose a connection they use once the bindings are `bindings`: those it no longer reaches.
    ///
    /// - Parameters:
    ///   - bindings: The bindings after the change.
    ///   - renames: The connections that take new names in the change, such as one moved into a folder.
    /// - Returns: The automations, each once.
    package func automations(
        losingWith bindings: ConnectionBindings,
        renames: [ConnectionRename] = []
    ) -> [Automation] {
        let newNames = Dictionary(renames.map { ($0.from, $0.to) }) { first, _ in first }
        var seen = Set<UUID>()
        var losing: [Automation] = []
        for name in snapshot.entries.map(\.name) {
            let after = bindings.binding(of: newNames[name] ?? name)
            for automation in users(of: name) where !seen.contains(automation.id) {
                let reach = ConnectionReach.project(automation.projectPath)
                guard snapshot.reaches(name, as: reach), !reach.reaches(after) else { continue }
                seen.insert(automation.id)
                losing.append(automation)
            }
        }
        return losing
    }

    /// The names of the projects and of Scratch `binding` holds, as the page lists them: the projects in the order of
    /// the tabs, a project not open by its folder's name, Scratch last.
    package func bindingNames(of binding: ConnectionBinding) -> [String] {
        let open = (app?.projects ?? []).compactMap { ConnectionReach.key(Self.projectPath(of: $0.project.root)) }
        let rank = Dictionary(open.enumerated().map { ($1, $0) }) { first, _ in first }
        let projects = binding.projects.compactMap(ConnectionReach.key).sorted { one, other in
            (rank[one] ?? Int.max, projectName(at: one)) < (rank[other] ?? Int.max, projectName(at: other))
        }
        return projects.map(projectName(at:)) + (binding.scratch ? [Self.scratchName] : [])
    }

    /// What the page calls Scratch among the projects of a binding.
    package static let scratchName = "Scratch"

    /// The folder of the project at `root` as automations and bindings keep it.
    package static func projectPath(of root: URL) -> String {
        root.path(percentEncoded: false)
    }

    /// `names` short enough for a row: `Primrose, Shop`, or the first two and how many more, `Primrose, Shop +2`.
    package static func chip(_ names: [String]) -> String {
        guard names.count > 2 else { return names.joined(separator: ", ") }
        return names.prefix(2).joined(separator: ", ") + " +\(names.count - 2)"
    }

    /// `names` as a sentence: `Primrose`, `Primrose and Shop`, `Primrose, Shop and Scratch`.
    package static func sentence(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    private func missingConnection(of automation: Automation) -> String? {
        snapshot.missingConnection(ofTools: automation.tools)
    }

    /// True when a value of `secret` is in Keychain.
    ///
    /// - Throws: `AutomationActionError.refused`, with why Keychain can't tell.
    package func hasValue(_ secret: String, in connection: String) async throws(AutomationActionError) -> Bool {
        guard let config = services?.connections else { return false }
        do throws(ConnectionSecretError) {
            return try await config.secrets.hasValue(secret, in: connection)
        } catch {
            throw .refused(reason: error.description)
        }
    }

    // MARK: - Start and stop

    /// Reads the files and starts following them; a server is only talked to when asked (``check(_:)``).
    func start() async {
        guard let services, watching == nil else { return }
        await services.connections.recoverMoves()
        let migration = await moveFoldersIntoNames(services.connections)
        await refresh()
        await follow(migration, in: services.folder)
        // A test's or a harness's folder shares the service in Keychain with the user's connections, and names none.
        if services.usesStandardFolder { leftValues = removeLeftValues(services.connections) }
        // The data folder holds much else: only the one file an agent or an editor changes counts.
        let suffix = "/\(ConnectionsConfig.fileName)"
        let events = watcher.changes(under: services.folder.url, latency: .seconds(1))
        watching = Task { [weak self] in
            for await batch in events where batch.contains(where: { $0.path.hasSuffix(suffix) }) {
                await self?.refresh()
            }
        }
    }

    /// Takes folders into the connections' names once, for the files of a Drakkar from before that.
    private func moveFoldersIntoNames(_ config: ConnectionsConfig) async -> ConnectionsMigration? {
        do throws(ConnectionsConfigError) {
            return try await config.moveFoldersIntoNames()
        } catch {
            Self.log.error("Folders stayed out of connections' names: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Makes what goes by a connection's name follow the names the move of folders into them gave, and tells of
    /// folders it renamed.
    ///
    /// Automations follow on every start until all of them did, so a crash or a refused edit only delays it.
    private func follow(_ migration: ConnectionsMigration?, in folder: AppSupportFolder) async {
        for rename in migration?.connections ?? [] {
            guard let entry = entry(named: rename.to), entry.change != nil, let current = entry.current else {
                continue
            }
            await noteRename(of: Connection(name: rename.from, kind: current.kind), to: rename.to, in: folder)
        }
        if migration?.connections.isEmpty == false { await refresh() }
        guard let config = services?.connections else { return }
        let toFollow = await config.renamesToFollow()
        let isFollowed = await followRenames(toFollow)
        if isFollowed, !toFollow.isEmpty { await config.followed() }
        guard let migration, !migration.folders.isEmpty else { return }
        let renamedFolders = Set(migration.folders.map(\.to))
        let moved = migration.connections.compactMap { entry(named: $0.to)?.shown }
            .filter { $0.folder.map(renamedFolders.contains) == true }
        app?.noticeCenter.post(
            .automation(
                .foldersRenamed(
                    migration.folders,
                    example: Self.exampleTool(of: moved),
                    automationsFollowed: isFollowed
                )
            ),
            category: nil,
            in: app?.appNoticeWindow
        )
    }

    /// A tool to show what the new names look like: an SSH connection's, which needs no server's answer.
    private static func exampleTool(of connections: [Connection]) -> String? {
        if let ssh = connections.first(where: { if case .ssh = $0.kind { true } else { false } }) {
            return "\(ssh.name).exec"
        }
        return connections.first { $0.kind != .secret }.map(\.name)
    }

    /// Asks the app to show Settings › Connections, as a notice's link does.
    package func showPage() {
        isPageToShow = true
    }

    /// The UI opened Settings › Connections as ``isPageToShow`` asked.
    package func pageShown() {
        isPageToShow = false
    }

    private func removeLeftValues(_ config: ConnectionsConfig) -> Task<Void, Never> {
        Task {
            do throws(ConnectionsConfigError) {
                let count = try await config.removeLeftValues()
                if count > 0 { Self.log.notice("Removed \(count, privacy: .public) values of deleted connections") }
            } catch {
                Self.log.error("Values of deleted connections stayed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Stops following the files and every check.
    func stop() {
        watching?.cancel()
        watching = nil
        checks.values.forEach { $0.cancel() }
        checks = [:]
    }

    /// Reads the files again.
    package func refresh() async {
        guard let services else { return }
        reads += 1
        let current = reads
        let read = await services.connections.snapshot()
        let log = AgentChangeLog(folder: services.folder)
        let waiting = read.entries.filter { $0.change != nil }.compactMap(\.current)
        let found = waiting.isEmpty ? [:] : await readingFiles { log.authors(ofConnections: waiting) }
        // Only an older read gives way: whoever awaits this one acts on the snapshot right after, so it must hold
        // what they just wrote even while a newer read, such as the watcher's, is still under way.
        guard current > applied else { return }
        applied = current
        let synced = SyncedPart(read)
        snapshot = read
        if found != authors { authors = found }
        isRead = true
        if synced != lastSynced {
            lastSynced = synced
            app?.connectionsSync?.connectionsChanged()
        }
    }

    /// What of the files the servers that sync connections get: the allowed versions and the bindings.
    private struct SyncedPart: Equatable {
        var allowed: [Connection]
        var bindings: ConnectionBindings

        init(_ snapshot: ConnectionsSnapshot) {
            allowed = snapshot.entries.compactMap(\.allowed)
            bindings = snapshot.bindings
        }
    }

    // MARK: - Checks

    /// Talks to a server through its last allowed config: `connecting…`, then the result.
    ///
    /// A plain secret has no server to talk to. A check running for the same connection stops first, and from here on
    /// ``checkOnce(_:)`` leaves the connection alone.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - asksToTrust: Whether an SSH host nobody trusted yet puts its key to the user, as after Add; without it
    ///     the check only says so, as when a row is first shown.
    package func check(_ name: String, asksToTrust: Bool = false) {
        guard let services, let kind = (entry(named: name)?.allowed ?? entry(named: name)?.current)?.kind else {
            return
        }
        // Not before the guard: a value set ahead of a new connection's save checks nothing, and the save still has to.
        checked.insert(name)
        checks[name]?.cancel()
        switch kind {
        case .secret:
            return
        case .ssh(let server):
            guard entry(named: name)?.allowed != nil else { return }
            checkHost(name, server: server, asksToTrust: asksToTrust, services: services)
        case .mcpStdio, .mcpHTTP:
            let updates = services.connections.statuses(ofConnectionNamed: name, client: services.client)
            checks[name] = Task { [weak self] in
                for await status in updates {
                    // A cancelled check may still get what was on its way.
                    guard !Task.isCancelled else { return }
                    self?.note(status, of: name)
                }
            }
        }
    }

    private func note(_ status: MCPServerStatus, of name: String) {
        statuses[name] = status
        if case .connected(let listed) = status { tools[name] = listed }
    }

    /// Shows `status` as if a check had ended, for a screen of a state no server can be asked for.
    package func show(_ status: MCPServerStatus, of name: String) {
        note(status, of: name)
    }

    /// Shows the question about an SSH host as if a check had asked it, for a screen with no host to ask.
    package func show(_ question: SSHHostQuestion, of name: String) {
        hostQuestions[name] = question
    }

    /// Checks a connection unless that already happened since the app started; for what merely came into view.
    ///
    /// It never stops a check under way, which may be the one that asks to trust an SSH host, as after Add, and it
    /// asks nothing itself.
    package func checkOnce(_ name: String) {
        guard !checked.contains(name) else { return }
        check(name)
    }

    /// Checks once every MCP server, whose answers are what an automation can turn on; SSH offers its tool unasked.
    package func checkServersOnce() {
        for entry in snapshot.entries {
            switch (entry.allowed ?? entry.current)?.kind {
            case .mcpStdio, .mcpHTTP: checkOnce(entry.name)
            case .ssh, .secret, nil: break
            }
        }
    }

    // MARK: - Changing

    /// Saves what the user wrote in the form; a server that runs from now on is talked to at once.
    ///
    /// - Parameters:
    ///   - connection: The settings, under the name they are saved as.
    ///   - shown: What the form showed for that name, `nil` when it adds a new one.
    /// - Returns: Whether it runs now, or the file had changed outside the form and it waits for Allow.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func save(
        _ connection: Connection,
        replacing shown: Connection?
    ) async throws(AutomationActionError) -> ConnectionSaveResult {
        guard let config = services?.connections else { throw .noSuchAutomation }
        let result: ConnectionSaveResult
        do throws(ConnectionsConfigError) {
            result = try await config.saveFromForm(connection, replacing: shown)
        } catch {
            throw .refused(reason: error.description)
        }
        if shown == nil { keepValues(of: connection.name) }
        await refresh()
        if result == .allowed { check(connection.name) }
        return result
    }

    /// Keeps the path of an SSH connection's key on a server, or takes it away: only that server gets it.
    ///
    /// - Parameters:
    ///   - path: The key's path there; `nil` takes it away.
    ///   - host: The server's host id.
    ///   - name: The connection.
    /// - Throws: `AutomationActionError`.
    package func setMachineKey(_ path: String?, on host: String, of name: String) async throws(AutomationActionError) {
        guard let shown = entry(named: name)?.current, case .ssh(var server) = shown.kind else {
            throw .refused(reason: "\(name) isn't an SSH connection any more.")
        }
        if let path, !SSHServer.isKeyPath(path) {
            throw .refused(reason: "This key file can't be used. Write its whole path there, from / or ~/.")
        }
        server.machineKeys[host] = path
        var changed = shown
        changed.kind = .ssh(server)
        try await save(changed, replacing: shown)
    }

    /// Saves what an agent proposes: only the file, so it waits for Allow and the last allowed config goes on working.
    ///
    /// - Parameters:
    ///   - connection: The settings, with `${NAME}` for secrets.
    ///   - author: The agent, which the yellow block names.
    /// - Returns: The row after the save.
    /// - Throws: `AutomationActionError`.
    func propose(_ connection: Connection, by author: AgentChangeAuthor) async throws(AutomationActionError)
        -> ConnectionEntry?
    {
        guard let services else { throw .noSuchAutomation }
        let before = entry(named: connection.name)?.current
        do throws(ConnectionsConfigError) {
            try await services.connections.propose(connection)
        } catch {
            throw .refused(reason: error.description)
        }
        // The same settings again: whatever waits was not this agent's doing.
        if before != connection {
            let known = Set(snapshot.entries.map(\.name)).union([connection.name])
            let log = AgentChangeLog(folder: services.folder)
            let failure: PersistenceError? = await readingFiles {
                do throws(PersistenceError) {
                    try log.noteSave(of: connection, by: author, known: known)
                    return nil
                } catch {
                    return error
                }
            }
            if let failure {
                Self.log.error("Who saved a change was not noted: \(String(describing: failure), privacy: .private)")
            }
        }
        await refresh()
        return entry(named: connection.name)
    }

    /// Allows the version the user was shown, if it is still what the file holds.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - shown: What the yellow block showed; `nil` for a connection that left the file.
    /// - Throws: `AutomationActionError.refused` when the file changed since.
    package func allow(_ name: String, shown: Connection?) async throws(AutomationActionError) {
        guard let config = services?.connections else { throw .noSuchAutomation }
        do throws(ConnectionsConfigError) {
            try await config.allow(name, shown: shown)
        } catch {
            await refresh()
            throw .refused(reason: error.description)
        }
        await refresh()
        // The user is here and just said yes: a new SSH host asks now, not on a later try.
        check(name, asksToTrust: true)
    }

    /// Deletes a connection, offering Undo; its values stay in Keychain for as long as that works.
    ///
    /// - Parameter name: The connection.
    /// - Returns: The automations it stopped, by name.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func delete(_ name: String) async throws(AutomationActionError) -> [String] {
        guard let config = services?.connections, let entry = entry(named: name) else { throw .noSuchAutomation }
        let stopped = users(of: name).map(\.name)
        let place = snapshot.layout.place(of: .connection(name))
        do throws(ConnectionsConfigError) {
            try await config.remove(name)
        } catch {
            throw .refused(reason: error.description)
        }
        deleted[name]?.forget.cancel()
        deleted[name] = PendingDeletion(
            entry: entry,
            place: place,
            binding: snapshot.bindings.own(name),
            forget: forgetValues(of: name, config: config)
        )
        // A check under way would write the status of a name that is gone.
        checks[name]?.cancel()
        checks[name] = nil
        statuses[name] = nil
        tools[name] = nil
        hostQuestions[name] = nil
        checked.remove(name)
        await refresh()
        let until = (app?.noticeCenter.now ?? .now) + Self.undoWindow
        app?.noticeCenter.post(
            .automation(.connectionDeleted(name: name, stopped: stopped)),
            category: nil,
            // An agent deletes one with Settings closed: the notice with its Undo comes where the user is.
            in: app?.isSettingsInFront == true ? .settings : app?.appNoticeWindow,
            actionsLastUntil: until
        )
        return stopped
    }

    private func forgetValues(of name: String, config: ConnectionsConfig) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled else { return }
            self?.deleted[name] = nil
            do throws(ConnectionSecretError) {
                try await config.secrets.removeAll(of: name)
            } catch {
                Self.log.error("A deleted connection's values stayed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// True while the Undo of a deleted connection works.
    package func canUndoDelete(_ name: String) -> Bool {
        deleted[name] != nil
    }

    /// Undo of ``delete(_:)``: what was allowed comes back allowed, what waited for Allow goes on waiting.
    ///
    /// - Parameter name: The connection.
    /// - Throws: `AutomationActionError`; a name taken in the meantime changes nothing.
    package func undoDelete(_ name: String) async throws(AutomationActionError) {
        guard let config = services?.connections, let pending = deleted[name] else { throw .noSuchAutomation }
        pending.forget.cancel()
        deleted[name] = nil
        do throws(ConnectionsConfigError) {
            try await config.restore(pending.entry, binding: pending.binding, at: pending.place)
        } catch {
            throw .refused(reason: error.description)
        }
        await refresh()
        check(name)
    }

    /// Renames a connection with its values, keeping whether it was allowed.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - newName: Its new full name; one in another folder moves it there.
    ///   - whenRenamed: Runs as the list first holds the new name, before the automations that use it follow.
    /// - Throws: `AutomationActionError`, such as a name that's taken.
    package func rename(
        _ name: String,
        to newName: String,
        whenRenamed: () -> Void = {}
    ) async throws(AutomationActionError) {
        guard let services else { throw .noSuchAutomation }
        let before = snapshot
        do throws(ConnectionsConfigError) {
            try await services.connections.rename(name, to: newName)
        } catch {
            throw .refused(reason: error.description)
        }
        await apply([ConnectionRename(from: name, to: newName)], from: before, whenRenamed: whenRenamed)
    }

    /// Makes what goes by a connection's name follow the new names a change gave.
    ///
    /// - Parameters:
    ///   - renames: The new names.
    ///   - before: What was shown before the change.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    private func apply(
        _ renames: [ConnectionRename],
        from before: ConnectionsSnapshot,
        whenRenamed: () -> Void = {}
    ) async {
        guard let services else { return }
        for rename in renames {
            let name = rename.from
            let newName = rename.to
            if let waiting = before.entry(named: name).flatMap({ $0.change == nil ? nil : $0.current }) {
                await noteRename(of: waiting, to: newName, in: services.folder)
            }
            keepValues(of: newName)
            checks[name]?.cancel()
            checks[name] = nil
            checked.remove(name)
            // A check that ended carries over. One stopped here will never report, so the new name is still to be
            // checked.
            if let status = statuses.removeValue(forKey: name), status != .connecting {
                statuses[newName] = status
                checked.insert(newName)
            }
            if let listed = tools.removeValue(forKey: name) { tools[newName] = listed }
            hostQuestions[newName] = hostQuestions.removeValue(forKey: name)
        }
        await refresh()
        whenRenamed()
        await followRenames(renames)
    }

    /// Keeps the agent named on a renamed connection's waiting change: the note goes by the connection's name.
    private func noteRename(of connection: Connection, to newName: String, in folder: AppSupportFolder) async {
        let log = AgentChangeLog(folder: folder)
        let failure: PersistenceError? = await readingFiles {
            do throws(PersistenceError) {
                try log.noteRename(of: connection, to: newName)
                return nil
            } catch {
                return error
            }
        }
        if let failure {
            Self.log.error("A renamed change lost who saved it: \(String(describing: failure), privacy: .private)")
        }
    }

    /// Keeps the automations that use renamed connections working: their tools and secret go by the full names.
    ///
    /// - Returns: Whether every automation that used an old name follows it now.
    @discardableResult
    private func followRenames(_ renames: [ConnectionRename]) async -> Bool {
        guard let automations = app?.automations, !renames.isEmpty else { return true }
        var isFollowed = true
        for entry in automations.entries {
            guard var automation = entry.automation else { continue }
            let was = automation
            automation.tools = automation.tools.map { tool in
                if case .secret(let secret)? = AutomationToolName(tool),
                    let rename = renames.first(where: { $0.from == secret })
                {
                    return AutomationToolName.secret(rename.to).name
                }
                guard let rename = renames.first(where: { tool.hasPrefix("\($0.from).") }) else { return tool }
                return "\(rename.to)\(tool.dropFirst(rename.from.count))"
            }
            guard automation != was else { continue }
            do throws(AutomationActionError) {
                try await automations.edit(entry.slug, shown: entry.hash, edits: [.settings(automation)])
            } catch {
                isFollowed = false
                Self.log.error("An automation kept a renamed connection's old name: \(error, privacy: .private)")
            }
        }
        return isFollowed
    }

    /// Drops the pending removal of a deleted connection's values: `name` is in use again, with values of its own.
    private func keepValues(of name: String) {
        deleted[name]?.forget.cancel()
        deleted[name] = nil
    }

    // MARK: - Folders

    /// Adds a folder, empty or with a connection moved into it.
    ///
    /// - Parameters:
    ///   - name: The folder's name as typed; it is kept kebab-case.
    ///   - connection: A connection that moves into it, taking the folder into its name.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    /// - Returns: The new names.
    /// - Throws: `AutomationActionError.refused`, such as a name another folder has.
    @discardableResult
    package func addFolder(
        _ name: String,
        moving connection: String? = nil,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await changeFolders(whenRenamed: whenRenamed) { config throws(ConnectionsConfigError) in
            try await config.addFolder(name, moving: connection)
        }
    }

    /// Renames a folder; its connections take the new name.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - newName: Its new name as typed; it is kept kebab-case.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    /// - Returns: The connections' new names.
    /// - Throws: `AutomationActionError.refused`, such as a name another folder has.
    @discardableResult
    package func renameFolder(
        _ name: String,
        to newName: String,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await changeFolders(whenRenamed: whenRenamed) { config throws(ConnectionsConfigError) in
            try await config.renameFolder(name, to: newName)
        }
    }

    /// Deletes a folder; its connections stay, outside folders, under the names they have in it.
    ///
    /// - Parameters:
    ///   - name: The folder.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    /// - Returns: The connections' new names.
    /// - Throws: `AutomationActionError.refused`, such as when one of them would clash with another.
    @discardableResult
    package func deleteFolder(
        _ name: String,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await changeFolders(whenRenamed: whenRenamed) { config throws(ConnectionsConfigError) in
            try await config.removeFolder(name)
        }
    }

    /// Moves a connection to the end of a folder, or with `nil` out of folders, right under the one it was in.
    ///
    /// - Parameters:
    ///   - connection: The connection.
    ///   - folder: The folder, `nil` for none.
    ///   - whenRenamed: Runs as the list first holds the new name, before the automations that use it follow.
    /// - Returns: Its new name.
    /// - Throws: `AutomationActionError.refused`, such as when the folder has a connection of its name.
    @discardableResult
    package func move(
        _ connection: String,
        to folder: String?,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await changeFolders(whenRenamed: whenRenamed) { config throws(ConnectionsConfigError) in
            try await config.file(connection, in: folder)
        }
    }

    /// Moves a connection or a folder to another place in the list.
    ///
    /// - Parameters:
    ///   - item: The connection or the folder.
    ///   - place: Where it goes; a folder only goes to the top level.
    ///   - whenRenamed: Runs as the list first holds a new name, before the automations that use it follow.
    /// - Returns: The connection's new name when it changed folder.
    /// - Throws: `AutomationActionError.refused`.
    @discardableResult
    package func move(
        _ item: ConnectionListItem,
        to place: ConnectionListPlace,
        whenRenamed: ([ConnectionRename]) -> Void = { _ in }
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        try await changeFolders(whenRenamed: whenRenamed) { config throws(ConnectionsConfigError) in
            try await config.move(item, to: place)
        }
    }

    private func changeFolders(
        whenRenamed: ([ConnectionRename]) -> Void,
        _ change: (ConnectionsConfig) async throws(ConnectionsConfigError) -> [ConnectionRename]
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        guard let config = services?.connections else { throw .noSuchAutomation }
        let before = snapshot
        let renames: [ConnectionRename]
        do throws(ConnectionsConfigError) {
            renames = try await change(config)
        } catch {
            throw .refused(reason: error.description)
        }
        await apply(renames, from: before) { whenRenamed(renames) }
        return renames
    }

    /// The automations that lose the connection `name` once it moves to `folder`: those it reaches now and its binding
    /// there, the folder's with its own, keeps out.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - folder: The folder it goes to, `nil` for the top level.
    /// - Returns: The automations.
    package func automations(losing name: String, movingTo folder: String?) -> [Automation] {
        let after = (folder.map(snapshot.bindings.folder) ?? .none).union(snapshot.bindings.own(name))
        return users(of: name).filter { automation in
            let reach = ConnectionReach.project(automation.projectPath)
            return snapshot.reaches(name, as: reach) && !reach.reaches(after)
        }
    }

    /// Binds a folder to the agents of projects and of Scratch, from the next call of an agent and the next run on; a
    /// run under way ends with what it started with, and an agent gets a secret when it starts.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - binding: Its projects, by folder, and Scratch.
    ///   - notifying: Whether a notice with Undo tells of the automations it stopped; Undo itself tells nothing.
    /// - Returns: The automations it stopped, by name.
    /// - Throws: `AutomationActionError.refused`.
    @discardableResult
    package func bind(
        folder: String,
        to binding: ConnectionBinding,
        notifying: Bool = true
    ) async throws(AutomationActionError) -> [String] {
        try await bind(.folder(folder), to: binding, notifying: notifying)
    }

    /// Binds a connection to the agents of projects and of Scratch beside its folder's, as ``bind(folder:to:notifying:)``.
    @discardableResult
    package func bind(
        connection: String,
        to binding: ConnectionBinding,
        notifying: Bool = true
    ) async throws(AutomationActionError) -> [String] {
        try await bind(.connection(connection), to: binding, notifying: notifying)
    }

    /// Undo of a binding a notice told of: the folder or the connection is bound as it was, quietly.
    package func undoBinding(_ change: ConnectionBindingChange) async throws(AutomationActionError) {
        _ = try await bind(change.target, to: change.was, notifying: false)
    }

    /// The automations a new binding of `target` stops, by name.
    package func automations(stoppedBy binding: ConnectionBinding, of target: ConnectionBindingChange.Target)
        -> [Automation]
    {
        automations(losingWith: bindings(with: binding, of: target))
    }

    /// The binding `target` has now.
    package func binding(of target: ConnectionBindingChange.Target) -> ConnectionBinding {
        switch target {
        case .folder(let name): snapshot.bindings.folder(name)
        case .connection(let name): snapshot.bindings.own(name)
        }
    }

    private func bindings(with binding: ConnectionBinding, of target: ConnectionBindingChange.Target)
        -> ConnectionBindings
    {
        switch target {
        case .folder(let name): snapshot.bindings.binding(folder: name, to: binding)
        case .connection(let name): snapshot.bindings.binding(connection: name, to: binding)
        }
    }

    private func bind(
        _ target: ConnectionBindingChange.Target,
        to binding: ConnectionBinding,
        notifying: Bool
    ) async throws(AutomationActionError) -> [String] {
        guard let config = services?.connections else { throw .noSuchAutomation }
        let was = self.binding(of: target)
        let stopped = automations(stoppedBy: binding, of: target).map(\.name)
        do throws(ConnectionsConfigError) {
            switch target {
            case .folder(let name): try await config.bind(folder: name, to: binding)
            case .connection(let name): try await config.bind(connection: name, to: binding)
            }
        } catch {
            throw .refused(reason: error.description)
        }
        await refresh()
        // A binding changes nothing anybody has to undo, unless it stopped automations.
        guard notifying, !stopped.isEmpty else { return stopped }
        let change = ConnectionBindingChange(
            target: target,
            binding: binding,
            names: bindingNames(of: binding),
            was: was,
            stopped: stopped
        )
        app?.noticeCenter.post(.automation(.bound(change)), category: nil, in: .settings)
        return stopped
    }

    // MARK: - Secrets

    /// Keeps a value the user typed, in Keychain; the connection is talked to again.
    ///
    /// - Parameters:
    ///   - value: The value, which goes nowhere else.
    ///   - secret: Its `${NAME}`.
    ///   - connection: The connection.
    /// - Throws: `AutomationActionError.refused`, with why Keychain took no value.
    package func setValue(_ value: String, for secret: String, in connection: String)
        async
        throws(AutomationActionError)
    {
        guard let config = services?.connections else { throw .noSuchAutomation }
        do throws(ConnectionSecretError) {
            try await config.secrets.set(value, for: secret, in: connection)
        } catch {
            throw .refused(reason: error.description)
        }
        check(connection)
        app?.connectionsSync?.connectionsChanged()
    }

    /// Keeps a pasted SSH key and the passphrase the user typed, in Keychain.
    ///
    /// - Parameters:
    ///   - key: The private key, `nil` for a key in a file.
    ///   - passphrase: The passphrase; empty when the key has none.
    ///   - connection: The connection.
    /// - Throws: `AutomationActionError.refused`, with why Keychain took no value.
    package func setSSHKey(_ key: String?, passphrase: String, in connection: String)
        async
        throws(AutomationActionError)
    {
        guard let config = services?.connections else { throw .noSuchAutomation }
        do throws(ConnectionSecretError) {
            if let key { try await config.secrets.set(key, for: ConnectionSecrets.sshKeyName, in: connection) }
            if !passphrase.isEmpty {
                try await config.secrets.set(passphrase, for: ConnectionSecrets.sshPassphraseName, in: connection)
            }
        } catch {
            throw .refused(reason: error.description)
        }
    }

    // MARK: - Import

    /// The word for where Import reads, such as `Claude`; `nil` when the agent keeps no servers of the user's.
    package var importSource: String? {
        importFile == nil ? nil : adapters.defaultAgent.kind.name.capitalized
    }

    private var importFile: URL? {
        adapters.defaultAgent.connectionsFile(environment: environment, home: services?.home ?? URL(filePath: "/"))
    }

    /// The file Import reads as the page names it, such as `~/.claude.json`.
    package var importPlace: String? {
        guard let path = importFile?.path(percentEncoded: false) else { return nil }
        let home = FilePaths.plainPath(of: services?.home ?? URL(filePath: "/"))
        return path.hasPrefix("\(home)/") ? "~\(path.dropFirst(home.count))" : path
    }

    /// Reads what can be imported from the agent's own settings; the file is never written.
    ///
    /// - Returns: The servers it offers, taken names left out with a reason.
    /// - Throws: `ConnectionConfigError` when the file can't be read at all.
    package func importOffer() async throws(ConnectionConfigError) -> ConnectionImport {
        guard let services,
            let file = adapters.defaultAgent.connectionsFile(environment: environment, home: services.home)
        else {
            return ConnectionImport()
        }
        // What comes in comes outside folders, where a folder's name and Drakkar's own are taken too.
        let names = snapshot.entries.map(\.name)
        let taken = Set(names.filter { ConnectionName.folder(of: $0) == nil })
            .union(snapshot.folderNames).union(names.map(ConnectionName.flat)).union([ConnectionName.reserved])
        return try await ConnectionImporter.read(file: file, taken: taken)
    }

    /// Adds what the user chose in Import: values go to Keychain first.
    ///
    /// - Parameter imported: A connection and its values from ``importOffer()``.
    /// - Throws: `AutomationActionError`.
    package func add(_ imported: ImportedConnection) async throws(AutomationActionError) {
        guard let config = services?.connections else { throw .noSuchAutomation }
        do throws(ConnectionsConfigError) {
            try await config.add(imported)
        } catch {
            throw .refused(reason: error.description)
        }
        keepValues(of: imported.connection.name)
        await refresh()
        check(imported.connection.name)
    }

    // MARK: - SSH

    private var knownHosts: SSHKnownHosts? {
        services.map { SSHKnownHosts(folder: $0.folder, processes: $0.processes) }
    }

    /// True when the user already trusted the server's key.
    package func isHostConfirmed(_ server: SSHServer) async -> Bool {
        guard let knownHosts else { return false }
        return await readingFiles { knownHosts.isConfirmed(server) }
    }

    /// Reads the keys the server offers, for the first connection's fingerprint dialog.
    package func scanHost(_ server: SSHServer) async -> [SSHHostKey] {
        await knownHosts?.scan(server) ?? []
    }

    /// Trusts keys the user looked at.
    ///
    /// - Throws: `AutomationActionError.refused` when the file can't be written.
    package func confirmHost(_ keys: [SSHHostKey]) throws(AutomationActionError) {
        do throws(PersistenceError) {
            try knownHosts?.confirm(keys)
        } catch {
            throw .refused(reason: "Couldn't save: \(error)")
        }
    }

    /// Trusts the key the user was asked about, and only it, then connects.
    ///
    /// - Parameter name: The connection.
    /// - Throws: `AutomationActionError.refused` when the file can't be written.
    package func trustHost(of name: String) throws(AutomationActionError) {
        guard let question = hostQuestions[name] else { return }
        do throws(PersistenceError) {
            try knownHosts?.replaceKeys(of: question.server, with: question.key)
        } catch {
            throw .refused(reason: "Couldn't save: \(error)")
        }
        hostQuestions[name] = nil
        check(name)
    }

    /// Takes the user's no to the question about a host: a first connection ends here, a changed key keeps asking.
    package func declineHost(of name: String) {
        guard let question = hostQuestions[name], question.was == nil else { return }
        hostQuestions[name] = nil
        statuses[name] = .failed(reason: Self.notTrusted)
    }

    /// The private keys in `~/.ssh`, for choosing one.
    package func keyFiles() async -> [SSHKeyFile] {
        guard let services else { return [] }
        return await SSHKeyFiles.list(home: services.home)
    }

    /// Why an SSH connection does not connect while nobody trusted its server's key; the panel offers to.
    package static let notTrusted =
        "Not connected: this server's key is not trusted yet. Check its fingerprint and trust it to connect."
    private static let keyChanged =
        "This server's key changed: it is not the one you trusted. If the server was reinstalled, trust the new key. "
        + "If not, someone may be in the way: do not connect, and ask whoever runs the server."

    private func checkHost(_ name: String, server: SSHServer, asksToTrust: Bool, services: AutomationServices) {
        hostQuestions[name] = nil
        statuses[name] = .connecting
        let hosts = SSHKnownHosts(folder: services.folder, processes: services.processes)
        checks[name] = Task { [weak self] in
            let state = await hosts.state(of: server)
            // Re-check after await: a newer check of this connection took over.
            guard !Task.isCancelled, let self else { return }
            switch state {
            case .unreachable:
                statuses[name] = .failed(reason: Self.unreachable(server, why: "it showed no host key"))
            case .timedOut:
                statuses[name] = .failed(reason: Self.unreachable(server, why: Self.noAnswer))
            case .unconfirmed(let key):
                if asksToTrust {
                    hostQuestions[name] = SSHHostQuestion(server: server, key: key)
                } else {
                    statuses[name] = .failed(reason: Self.notTrusted)
                }
            case .changed(let key, let was):
                hostQuestions[name] = SSHHostQuestion(server: server, key: key, was: was)
                statuses[name] = .failed(reason: Self.keyChanged)
            case .confirmed:
                await signIn(name, server: server, services: services)
            }
        }
    }

    /// Runs a command that does nothing, which shows that the key is on the server.
    private func signIn(_ name: String, server: SSHServer, services: AutomationServices) async {
        let runner = SSHConnectionRunner(
            folder: services.folder,
            connections: services.connections,
            processes: services.processes
        )
        let status: MCPServerStatus
        do throws(SSHExecError) {
            let result = try await runner.exec(connection: name, command: "true")
            status =
                result.succeeded
                ? .connected(tools: [Self.execTool])
                : .failed(reason: Self.unreachable(server, why: Self.lastLine(of: result.stderrText)))
        } catch {
            status = .failed(reason: error.description)
        }
        guard !Task.isCancelled else { return }
        note(status, of: name)
    }

    private static let execTool = MCPTool(
        name: "exec",
        description: "Run a command on this server",
        inputSchema: [:]
    )

    private static func unreachable(_ server: SSHServer, why: String) -> String {
        let port = server.port == 22 ? "" : ":\(server.port)"
        return "Could not reach \(server.user)@\(server.host)\(port): \(why). "
            + "Check Host, User and Port, and that this key is on the server."
    }

    /// Why a server that never answered failed: a slow one may answer on Retry.
    static let noAnswer = "the server did not answer within \(SSHKnownHosts.answerSeconds) seconds"

    /// The last line ssh wrote, as the middle of a sentence: without the `\r\n` it ends lines with, its `ssh: `
    /// and its full stop; a timeout says how long it waited.
    static func lastLine(of text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard var line = lines.last(where: { !$0.isEmpty }) else { return "the server refused" }
        if line.hasPrefix("ssh: ") { line.removeFirst("ssh: ".count) }
        if line.hasSuffix(".") { line.removeLast() }
        return line.localizedCaseInsensitiveContains("timed out") ? "\(line): \(noAnswer)" : line
    }
}
