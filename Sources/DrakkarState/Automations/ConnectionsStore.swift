import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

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
    /// How listing each MCP server's tools last went, for an automation's Tools tab; `.connecting` while it runs.
    package private(set) var statuses: [String: MCPServerStatus] = [:]
    /// The tools each server last listed, to a test or to Tools; they stay while a later one fails.
    package private(set) var tools: [String: [MCPTool]] = [:]
    /// What the user is asked about SSH hosts, by connection.
    package private(set) var hostQuestions: [String: SSHHostQuestion] = [:]
    /// The user's tests, by connection, while a card shows them: only Test connection starts one.
    package private(set) var tests: [String: ConnectionTestState] = [:]
    /// The last call of each connection that did not reach it, by connection, until a call or a test does.
    package private(set) var failedCalls: [String: ConnectionCallRecord] = [:]
    /// The agent that saved what the file holds, by connection, for those that saved it through Drakkar's tools.
    private(set) var authors: [String: AgentChangeAuthor] = [:]
    /// True while another part of the app asks to show Settings › Connections.
    package private(set) var isPageToShow = false
    /// The connection whose card the page opens on, as a notice's Open asks; `nil` for the page as it was.
    package private(set) var connectionToShow: String?
    /// The sign-ins of this Mac and of the servers to the MCP servers that ask for one.
    package let signIns: ConnectionSignInsStore

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let adapters: AgentAdapterSet
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let watcher: any FileWatcher
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var testRuns: [String: Task<Void, Never>] = [:]
    /// The MCP servers whose tools were listed since the app started, which ``listToolsOnce()`` leaves alone.
    @ObservationIgnored private var listed: Set<String> = []
    /// The start of the run of failed calls of each connection a notice told of: one notice until a call gets through.
    @ObservationIgnored private var toldCalls: [String: Date] = [:]
    /// True once the journal of calls was read: failures from before then are shown, not told.
    @ObservationIgnored private var callsRead = false
    @ObservationIgnored private var callReads = 0
    /// When the store was made: a server's call that ended before it is shown, not told.
    @ObservationIgnored private let madeAt = Date()
    /// Connections deleted whose Undo still works, by name.
    @ObservationIgnored private var deleted: [String: PendingDeletion] = [:]
    /// Erasures of deleted connections' values under way, by name, with why one failed: a new connection of that name
    /// waits for its end, so no value set for it goes with them.
    @ObservationIgnored private var erasures: [String: Task<ConnectionSecretError?, Never>] = [:]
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

    private static let log = DrakkarLog(.automations)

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
        signIns = ConnectionSignInsStore(services: services)
        signIns.connections = self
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

    /// The plain secrets the agents of `target` start with, by variable: those bound to its project, every one the
    /// agent lets in for Scratch (``ConnectionEnv/reachesScratch(_:)``); none of two that clash.
    ///
    /// A value Keychain can't give is left out, with a line in the log; the agent starts without it. Scratch reads
    /// without Keychain's dialogs: it takes every secret, and a dialog for each one this build may not read yet would
    /// stand between the user and Scratch.
    ///
    /// - Parameter target: The project, by root, or Scratch.
    /// - Returns: The values by variable.
    package func agentEnvironment(for target: ConnectionTarget) async -> [String: String] {
        guard let config = services?.connections else { return [:] }
        let pick = ConnectionEnv.pick(snapshot.envSecrets, for: target, by: ConnectionReach.key)
        var environment: [String: String] = [:]
        for (variable, name) in pick.connections {
            guard let connection = snapshot.entry(named: name)?.allowed else { continue }
            if target == .scratch {
                do throws(KeychainError) {
                    let secret = connection.shortName
                    let values = try await config.secrets.values(of: [secret], in: connection.name, asking: false)
                    if let value = values[secret] { environment[variable] = value }
                } catch {
                    Self.log.error("A secret stays out of Scratch", detail: "\(name): \(error.description)")
                }
                continue
            }
            do throws(ConnectionRefusal) {
                if let value = try await config.secrets.select(for: connection).values[connection.shortName] {
                    environment[variable] = value
                }
            } catch {
                Self.log.error("A secret stays out of an agent", detail: error.description)
            }
        }
        return environment
    }

    /// The plain secrets `automation` turned on in Tools, by variable, as a session that goes on from its run gets them;
    /// none of two that clash, and for one of a project none not bound to it.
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
                Self.log.error("A secret stays out of a session", detail: error.description)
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

    /// The automations that use the connection `name`.
    func users(of name: String) -> [Automation] {
        entries(using: name).compactMap(\.automation)
    }

    /// The automations of this Mac that use the connection `name`, by their names.
    func macAutomations(using name: String) -> [String] {
        (app?.automations.ownEntries ?? []).compactMap(\.automation).filter { Self.uses($0, name) }.map(\.name)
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
    /// - Returns: `connection tracker deleted`, `primrose.landing is bound to Primrose and Shop`, or
    ///   `ZABBIX_TOKEN isn't bound to Primrose` for one bound to no one.
    package func stopReason(of automation: Automation) -> String? {
        guard isRead else { return nil }
        if let missing = missingConnection(of: automation) { return "connection \(missing) deleted" }
        guard let bound = snapshot.unreachable(tools: automation.tools, projectPath: automation.projectPath),
            let project = automation.projectPath
        else { return nil }
        let names = bindingNames(of: bound.binding)
        guard !names.isEmpty else { return "\(bound.connection) isn't bound to \(projectName(at: project))" }
        return "\(bound.connection) is bound to \(Self.sentence(names))"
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

    /// The names of the projects `binding` holds, as the page lists them: in the order of the tabs, a project not open
    /// by its folder's name.
    package func bindingNames(of binding: ConnectionBinding) -> [String] {
        let open = (app?.projects ?? []).compactMap { ConnectionReach.key(Self.projectPath(of: $0.project.root)) }
        let rank = Dictionary(open.enumerated().map { ($1, $0) }) { first, _ in first }
        let projects = binding.projects.compactMap(ConnectionReach.key).sorted { one, other in
            (rank[one] ?? Int.max, projectName(at: one)) < (rank[other] ?? Int.max, projectName(at: other))
        }
        return projects.map(projectName(at:))
    }

    /// What the page calls Scratch.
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

    /// The connections of the automation's tools and secrets that Connections lacks.
    ///
    /// Such a connection was deleted, or renamed outside Drakkar. Empty until the list is read.
    package func missingConnections(of automation: Automation) -> [String] {
        guard isRead else { return [] }
        return snapshot.missingConnections(ofTools: automation.tools)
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

    /// Reads the files and starts following them; a server is only talked to when the user tests it (``test(_:)``)
    /// or an automation's Tools lists what it offers.
    func start() async {
        guard let services, watching == nil else { return }
        await services.connections.recoverMoves()
        let migration = await moveFoldersIntoNames(services.connections)
        await refresh()
        await refreshCalls()
        await follow(migration, in: services.folder)
        // A test's or a harness's folder shares the service in Keychain with the user's connections, and names none.
        if services.usesStandardFolder { leftValues = removeLeftValues(services.connections) }
        // The data folder holds much else: only the file an agent or an editor changes and the journal of calls,
        // which the runs of automations write too, count.
        let suffix = "/\(ConnectionsConfig.fileName)"
        let calls = "/\(ConnectionCallJournal.fileName)"
        let events = watcher.changes(under: services.folder.url, latency: .seconds(1))
        watching = Task { [weak self] in
            for await batch in events {
                if batch.contains(where: { $0.path.hasSuffix(suffix) }) { await self?.refresh() }
                if batch.contains(where: { $0.path.hasSuffix(calls) }) { await self?.refreshCalls() }
            }
        }
    }

    /// Takes folders into the connections' names once, for the files of a Drakkar from before that.
    private func moveFoldersIntoNames(_ config: ConnectionsConfig) async -> ConnectionsMigration? {
        do throws(ConnectionsConfigError) {
            return try await config.moveFoldersIntoNames()
        } catch {
            Self.log.error("Folders stayed out of connections' names", error: error)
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
            var before = current
            before.name = rename.from
            await noteRename(of: before, to: rename.to, in: folder)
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
    ///
    /// - Parameter connection: The connection whose card it opens on; `nil` for the page as it was.
    package func showPage(_ connection: String? = nil) {
        connectionToShow = connection
        isPageToShow = true
    }

    /// The UI opened Settings › Connections as ``isPageToShow`` asked.
    package func pageShown() {
        isPageToShow = false
        connectionToShow = nil
    }

    /// Waits for the start's removal of values no connection names: a change that moves or keeps values outside the
    /// files' names, such as a rename, a delete waiting for Undo or an add, would lose them to it.
    private func waitForLeftValues() async {
        await leftValues?.value
    }

    private func removeLeftValues(_ config: ConnectionsConfig) -> Task<Void, Never> {
        Task {
            do throws(ConnectionsConfigError) {
                let count = try await config.removeLeftValues()
                if count > 0 { Self.log.notice("Removed \(count) values of deleted connections") }
            } catch {
                Self.log.error("Values of deleted connections stayed", error: error)
            }
        }
    }

    /// Stops following the files, every listing and every test.
    func stop() {
        watching?.cancel()
        watching = nil
        checks.values.forEach { $0.cancel() }
        checks = [:]
        testRuns.values.forEach { $0.cancel() }
        testRuns = [:]
        signIns.stop()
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

    // MARK: - Tools of MCP servers

    /// Lists once every MCP server's tools, which are what an automation's Tools can turn on.
    ///
    /// SSH offers its tool unasked. It is no test: a card shows only what the user's own test found.
    package func listToolsOnce() {
        guard let services else { return }
        for entry in snapshot.entries where !listed.contains(entry.name) && checks[entry.name] == nil {
            switch entry.allowed?.kind {
            case .mcpStdio, .mcpHTTP: break
            case .ssh, .secret, nil: continue
            }
            let name = entry.name
            listed.insert(name)
            let updates = services.connections.statuses(ofConnectionNamed: name, client: services.client)
            checks[name] = Task { [weak self] in
                for await status in updates {
                    // A cancelled listing may still get what was on its way.
                    guard !Task.isCancelled else { return }
                    self?.note(status, of: name)
                }
                self?.checks[name] = nil
            }
        }
    }

    private func note(_ status: MCPServerStatus, of name: String) {
        statuses[name] = status
        if case .connected(let listed) = status { tools[name] = listed }
    }

    /// Shows `status` as if a listing had ended, for a screen of a state no server can be asked for.
    package func show(_ status: MCPServerStatus, of name: String) {
        note(status, of: name)
    }

    /// Shows the question about an SSH host as if a test had asked it, for a screen with no host to ask.
    package func show(_ question: SSHHostQuestion, of name: String) {
        hostQuestions[name] = question
    }

    /// Shows `test` as if the user's test had come to it, for a screen with no server to test.
    package func show(_ test: ConnectionTestState, of name: String) {
        testRuns.removeValue(forKey: name)?.cancel()
        tests[name] = test
    }

    /// Shows a failed last call as if the journal held it, for a screen with no agent to call.
    package func show(_ call: ConnectionCallRecord, of name: String) {
        failedCalls[name] = call
        toldCalls[name] = call.failingSince
    }

    // MARK: - Tests

    /// Tests a connection as the user asked: `running`, then what it found, which its card shows.
    ///
    /// It tests what runs, the last allowed config; a test of the same connection under way stops first. An SSH host
    /// nobody trusted yet puts its key to the user before the test goes on. A test that gets through ends a failed
    /// last call.
    ///
    /// - Parameter name: The connection.
    package func test(_ name: String) {
        guard let services, let entry = entry(named: name) else { return }
        testRuns.removeValue(forKey: name)?.cancel()
        guard let connection = entry.allowed else {
            tests[name] = .failed(Self.waitsForAllow)
            return
        }
        switch connection.kind {
        case .secret:
            tests[name] = nil
        case .ssh(let server):
            tests[name] = .running
            if hostQuestions[name]?.was == nil { hostQuestions[name] = nil }
            testRuns[name] = Task { [weak self] in await self?.testHost(name, server: server, services: services) }
        case .mcpStdio, .mcpHTTP:
            tests[name] = .running
            testRuns[name] = Task { [weak self] in
                await self?.testServer(name, connection: connection, services: services)
            }
        }
    }

    /// Tests an HTTP MCP server without a key of its own, as Test would, once the user added or allowed it.
    ///
    /// One that asks for a sign-in shows SIGN-IN at once. A test under way goes on alone.
    private func testSignInServer(_ name: String) {
        guard testRuns[name] == nil, ConnectionSignInsStore.signInServer(of: entry(named: name)) != nil else { return }
        test(name)
    }

    /// Forgets the test of `name`, as its card goes or a field it tests changes; one under way stops.
    package func forgetTest(_ name: String) {
        testRuns.removeValue(forKey: name)?.cancel()
        tests[name] = nil
        // The question of a first connection goes with its test; a changed key stays for Trust the new key….
        if hostQuestions[name]?.was == nil { hostQuestions[name] = nil }
    }

    /// Why a connection added outside Drakkar is not tested before the user allows it.
    static let waitsForAllow = ConnectionFailure(
        .other("Waits for Allow"),
        detail: "Nothing of this config runs before you allow it.",
        fix: "Look at what it runs above, and allow it to test it."
    )

    private func testHost(_ name: String, server: SSHServer, services: AutomationServices) async {
        let place = SSHConnectionRunner.place(of: server)
        let hosts = SSHKnownHosts(folder: services.folder, processes: services.processes)
        let state = await hosts.state(of: server)
        // Re-check after await: a newer test of this connection, or the card's going, took over.
        guard !Task.isCancelled else { return }
        switch state {
        case .unreachable:
            await finish(name, .failed(Self.unreachable(place)))
        case .timedOut:
            await finish(name, .failed(.timedOut(place, seconds: SSHKnownHosts.answerSeconds)))
        case .unconfirmed(let key):
            // The test goes on as the user answers: Trust tests again, Cancel ends it (``declineHost(of:)``).
            hostQuestions[name] = SSHHostQuestion(server: server, key: key)
        case .confirmed:
            let runner = SSHConnectionRunner(
                folder: services.folder,
                connections: services.connections,
                processes: services.processes
            )
            let outcome = await Self.signIn(place: place) { () throws(SSHExecError) in
                try await runner.exec(connection: name, command: "true", timeout: Self.signInLimit)
            }
            guard !Task.isCancelled else { return }
            if Self.refusedHostKey(outcome) {
                let question = await hosts.changedKey(of: server)
                guard !Task.isCancelled else { return }
                if let question { hostQuestions[name] = question }
            }
            await finish(name, outcome)
        }
    }

    /// Whether `ssh` did not sign in because the host's key is not the one trusted.
    private static func refusedHostKey(_ outcome: ConnectionTestState) -> Bool {
        if case .failed(let failure) = outcome { failure.cause == .keyChanged } else { false }
    }

    private func testServer(_ name: String, connection: Connection, services: AutomationServices) async {
        let resolved: ResolvedConnection
        do throws(ConnectionRefusal) {
            resolved = try await services.connections.resolved(named: name)
        } catch {
            guard !Task.isCancelled else { return }
            await finish(name, .failed(Self.refusal(error.description)))
            return
        }
        let result = await services.client.test(resolved)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let listed):
            note(.connected(tools: listed), of: name)
            await finish(name, .passed(.started(tools: listed.count)))
        case .failure(let failure):
            await finish(name, .failed(Self.keyFailure(failure, of: connection)))
        }
    }

    /// Shows what a test found; one that got through ends the failed last call, and the next failure is told again.
    private func finish(_ name: String, _ outcome: ConnectionTestState) async {
        tests[name] = outcome
        testRuns[name] = nil
        if case .failed(let failure) = outcome, failure.cause == .needsSignIn {
            await signIns.readThisMac([name], tellsExpiry: false)
        }
        guard case .passed = outcome, let services else { return }
        let journal = ConnectionCallJournal(folder: services.folder)
        let caller = Self.testCaller
        await readingFiles { journal.note(name, failure: nil, caller: caller) }
        await refreshCalls()
    }

    /// Who a test is, in the journal of calls.
    private static let testCaller = "a test"

    /// The time a test's sign-in may take: past `ConnectTimeout`, which ends it first.
    static let signInLimit = Duration.seconds(SSHKnownHosts.answerSeconds + 5)

    /// Signs in with `exec` running `true`, which shows that the key is on the server, and says how long it took.
    static func signIn(
        place: ConnectionFailure.SSHPlace,
        _ exec: () async throws(SSHExecError) -> ProcessResult
    ) async -> ConnectionTestState {
        let clock = ContinuousClock()
        let start = clock.now
        do throws(SSHExecError) {
            let result = try await exec()
            guard result.succeeded else {
                return .failed(
                    .ssh(stderr: result.stderrText, place: place, answerSeconds: SSHKnownHosts.answerSeconds)
                )
            }
            let took = clock.now - start
            let seconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
            return .passed(.connected(seconds: seconds))
        } catch {
            switch error {
            case .hostNotConfirmed: return .failed(.notTrusted)
            case .timedOut: return .failed(.timedOut(place, seconds: SSHKnownHosts.answerSeconds))
            case .failed(let failure): return .failed(failure)
            case .refused, .notSSH, .cancelled, .local: return .failed(refusal(error.description))
            }
        }
    }

    private static func unreachable(_ place: ConnectionFailure.SSHPlace) -> ConnectionFailure {
        ConnectionFailure(
            .other("Couldn't reach the server"),
            detail: "\(place.host):\(place.port) showed no host key.",
            fix: "Check Host and Port, and that the server runs sshd."
        )
    }

    /// A reason Drakkar itself gave, such as a value missing in Keychain: its first sentence is the short one.
    private static func refusal(_ text: String) -> ConnectionFailure {
        var words = text.split(separator: "\n").first.map(String.init) ?? text
        if let stop = words.firstRange(of: ". ") { words = String(words[..<stop.lowerBound]) }
        if words.hasSuffix(".") { words.removeLast() }
        return ConnectionFailure(.other(words), detail: text)
    }

    /// A 401 of a server that sends a key says the key was refused; one that sends none asks for a sign-in.
    static func keyFailure(_ failure: ConnectionFailure, of connection: Connection) -> ConnectionFailure {
        guard failure.cause == .needsSignIn, connection.sendsKey else { return failure }
        return ConnectionFailure(
            .keyNotAccepted,
            detail: "The server answered 401: it did not take the key.",
            fix: "The key may be wrong or expired: set a new one."
        )
    }

    // MARK: - Testing a form

    /// What Add connection tests, nothing of it saved yet.
    package enum Draft: Sendable {
        /// An SSH host, with the key pasted in the form, `nil` for one in a file, and the passphrase typed.
        case ssh(SSHServer, pastedKey: String?, passphrase: String)
        /// MCP servers from the JSON, with the values typed for their secrets.
        case mcp([Connection], values: [String: String])
    }

    /// What a test of a form found, with the host key to trust when that is what stands in the way.
    package struct DraftResult: Sendable, Hashable {
        package var state: ConnectionTestState
        /// The key the host shows when nobody trusted it yet or it changed: the form offers to trust it.
        package var hostKey: SSHHostKey?

        package init(state: ConnectionTestState, hostKey: SSHHostKey? = nil) {
            self.state = state
            self.hostKey = hostKey
        }
    }

    /// Tests what Add connection holds before anything is saved.
    ///
    /// - Parameter draft: The host or the servers, as typed.
    /// - Returns: What the test found.
    package func test(_ draft: Draft) async -> DraftResult {
        guard let services else { return DraftResult(state: .failed(Self.refusal("Drakkar is closing."))) }
        switch draft {
        case .ssh(let server, let pastedKey, let passphrase):
            return await testDraftHost(server, pastedKey: pastedKey, passphrase: passphrase, services: services)
        case .mcp(let servers, let values):
            var count = 0
            var asksSignIn = false
            for server in servers {
                let resolved: ResolvedConnection
                do throws(ConnectionConfigError) {
                    let filled = try server.resolving(secrets: values.filter { !$0.value.isEmpty })
                    resolved = ResolvedConnection(
                        connection: filled,
                        secrets: ConnectionSecretSet(values: values),
                        sendsKey: server.sendsKey
                    )
                } catch {
                    let missing = server.secretNames.first { (values[$0] ?? "").isEmpty } ?? server.name
                    return DraftResult(
                        state: .failed(
                            ConnectionFailure(
                                .other("\(missing) has no value"),
                                detail: "\(missing) has no value yet.",
                                fix: "Type its value under the config."
                            )
                        )
                    )
                }
                switch await services.client.test(resolved) {
                case .success(let tools):
                    count += tools.count
                case .failure(let failure):
                    var shown = Self.keyFailure(failure, of: server)
                    // A server without a key of its own is signed in to on its card, once added.
                    if shown.cause == .needsSignIn {
                        asksSignIn = true
                        continue
                    }
                    if servers.count > 1 { shown.detail = "\(server.name): \(shown.detail)" }
                    return DraftResult(state: .failed(shown))
                }
            }
            return DraftResult(state: .passed(asksSignIn ? .needsSignIn : .started(tools: count)))
        }
    }

    private func testDraftHost(
        _ server: SSHServer,
        pastedKey: String?,
        passphrase: String,
        services: AutomationServices
    ) async -> DraftResult {
        let place = SSHConnectionRunner.place(of: server)
        let hosts = SSHKnownHosts(folder: services.folder, processes: services.processes)
        let state = await hosts.state(of: server)
        switch state {
        case .unreachable:
            return DraftResult(state: .failed(Self.unreachable(place)))
        case .timedOut:
            return DraftResult(state: .failed(.timedOut(place, seconds: SSHKnownHosts.answerSeconds)))
        case .unconfirmed(let key):
            let failure = ConnectionFailure(
                .notTrusted,
                detail: "First connection to \(place.user)@\(place.host):\(place.port). Check that this is the "
                    + "server's fingerprint: \(key.typeName) \(key.fingerprint)",
                fix: "Trust it to test the connection."
            )
            return DraftResult(state: .failed(failure), hostKey: key)
        case .confirmed:
            let runner = SSHConnectionRunner(
                folder: services.folder,
                connections: services.connections,
                processes: services.processes
            )
            let outcome = await Self.signIn(place: place) { () throws(SSHExecError) in
                try await runner.exec(
                    draft: server,
                    pastedKey: pastedKey,
                    passphrase: passphrase,
                    command: "true",
                    timeout: Self.signInLimit
                )
            }
            guard Self.refusedHostKey(outcome), let changed = await hosts.changedKey(of: server) else {
                return DraftResult(state: outcome)
            }
            var failure = ConnectionFailure.keyChanged
            failure.detail += " Was \(changed.was ?? ""), now \(changed.key.typeName) \(changed.key.fingerprint)."
            return DraftResult(state: .failed(failure), hostKey: changed.key)
        }
    }

    /// Trusts the key a form's test showed for `server`, and only it.
    ///
    /// - Throws: `AutomationActionError.refused` when the file can't be written.
    package func trust(_ key: SSHHostKey, of server: SSHServer) throws(AutomationActionError) {
        do throws(PersistenceError) {
            try knownHosts?.replaceKeys(of: server, with: key)
        } catch {
            throw .refused(reason: "Couldn't save: \(error)")
        }
    }

    // MARK: - Calls

    /// Reads again how the last call of each connection went: a failure the user was not told of yet gets its notice,
    /// once until a call or a test gets through.
    ///
    /// Failures from before the first read are shown in their cards, not told: the app may have been closed for days.
    package func refreshCalls() async {
        guard let services else { return }
        callReads += 1
        let current = callReads
        let journal = ConnectionCallJournal(folder: services.folder)
        let records = await readingFiles { journal.records() }
        // Re-check after await: a newer read holds what was written since.
        guard current == callReads else { return }
        let failing = records.filter { $0.value.failure != nil && entry(named: $0.key) != nil }
        let tells = callsRead
        callsRead = true
        // A call that met a server asking for a sign-in may have found this Mac's expired: it is told as that.
        let askedForSignIn = failing.filter { name, record in
            record.failure?.cause == .needsSignIn && failedCalls[name] != record
        }
        if !askedForSignIn.isEmpty {
            await signIns.readThisMac(askedForSignIn.keys.sorted(), tellsExpiry: tells)
            guard current == callReads else { return }
        }
        for (name, record) in failing.sorted(by: { $0.key < $1.key }) where toldCalls[name] != record.failingSince {
            toldCalls[name] = record.failingSince
            guard tells, let failure = record.failure else { continue }
            if failure.cause == .needsSignIn, signIns.isExpired(name) { continue }
            tell(name, failure)
        }
        for name in toldCalls.keys where failing[name] == nil { toldCalls[name] = nil }
        if failing != failedCalls { failedCalls = failing }
    }

    /// Notes the calls a server's host told of in this Mac's journal of calls, as if made here, the server named after
    /// the caller: its card and its notice follow them as they follow this Mac's, and a call that gets through
    /// anywhere ends the failure.
    ///
    /// A call older than the one the journal holds is older news; a failure that ended before the app started is
    /// shown, not told, as one this Mac's runs made while the app was closed.
    ///
    /// - Parameters:
    ///   - calls: The last call of each connection the host told of.
    ///   - server: The server's name.
    package func noteServerCalls(_ calls: [String: ConnectionCallRecord], on server: String) async {
        guard let services else { return }
        let known = calls.filter { entry(named: $0.key) != nil }
        guard !known.isEmpty else { return }
        let journal = ConnectionCallJournal(folder: services.folder)
        let kept = await readingFiles {
            var kept: [String: ConnectionCallRecord] = [:]
            for (name, call) in known {
                let caller = "\(call.caller ?? "a call") on \(server)"
                kept[name] = journal.merge(name, failure: call.failure, caller: caller, at: call.at)
            }
            return kept
        }
        for (name, record) in kept where record.failure != nil && record.at < madeAt {
            toldCalls[name] = record.failingSince
        }
        await refreshCalls()
    }

    private func tell(_ name: String, _ failure: ConnectionFailure) {
        app?.noticeCenter.post(
            .automation(.callFailed(connection: name, reason: failure.short)),
            category: .app,
            in: app?.isSettingsInFront == true ? .settings : app?.appNoticeWindow
        )
    }

    // MARK: - Changing

    /// Saves what the user wrote in the form; nothing is tested until the user asks.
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
        if shown == nil { try await endDeletion(of: connection.name) }
        let result: ConnectionSaveResult
        do throws(ConnectionsConfigError) {
            result = try await config.saveFromForm(connection, replacing: shown)
        } catch {
            throw .refused(reason: error.description)
        }
        await refresh()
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

    /// Marks the environment of an MCP or SSH connection's server; a plain secret has none.
    ///
    /// - Parameters:
    ///   - environment: The environment, `nil` for none.
    ///   - name: The connection.
    /// - Throws: `AutomationActionError`.
    package func setEnvironment(_ environment: ServerEnvironment?, of name: String) async throws(AutomationActionError)
    {
        guard let shown = entry(named: name)?.current, shown.kind != .secret else {
            throw .refused(reason: "\(name) is a plain secret: it has no environment.")
        }
        var changed = shown
        changed.environment = environment
        guard changed != shown else { return }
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
        // A deleted connection's values must never reach what an agent wrote under its name, even once allowed.
        if before == nil { try await endDeletion(of: connection.name) }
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
                Self.log.error("Who saved a change was not noted", error: failure)
            }
        }
        await refresh()
        return entry(named: connection.name)
    }

    /// Allows the version the user was shown, if it is still what the file holds, and tests it when a sign-in may serve
    /// it (``testSignInServer(_:)``).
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
        testSignInServer(name)
    }

    /// Deletes a connection, offering Undo; its values stay in Keychain for as long as that works.
    ///
    /// - Parameter name: The connection.
    /// - Returns: The automations it stopped, by name.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func delete(_ name: String) async throws(AutomationActionError) -> [String] {
        await waitForLeftValues()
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
            forget: forgetValues(of: name)
        )
        // A listing or a test under way would write the status of a name that is gone.
        checks[name]?.cancel()
        checks[name] = nil
        forgetTest(name)
        statuses[name] = nil
        tools[name] = nil
        hostQuestions[name] = nil
        listed.remove(name)
        if let folder = services?.folder {
            let journal = ConnectionCallJournal(folder: folder)
            await readingFiles { journal.forget(name) }
        }
        failedCalls[name] = nil
        toldCalls[name] = nil
        signIns.forget(name)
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

    private func forgetValues(of name: String) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled, let self else { return }
            do throws(AutomationActionError) {
                try await endDeletion(of: name)
            } catch {
                Self.log.error("A deleted connection's values stayed", error: error)
            }
        }
    }

    /// The task that erases a deleted connection's values when its Undo window ends; `nil` once nothing waits.
    func pendingErase(of name: String) -> Task<Void, Never>? {
        deleted[name]?.forget
    }

    /// Ends the pending deletion of `name` now: its Undo goes and the deleted connection's values are erased.
    ///
    /// A new connection of that name calls it before it is written, so it starts with none of those values, and no
    /// value set for it later goes when the old Undo window ends. An erase under way already is waited for.
    ///
    /// - Throws: `AutomationActionError.refused` when Keychain kept the values; the name is not to be used then.
    private func endDeletion(of name: String) async throws(AutomationActionError) {
        if let failure = await erasingDeletion(of: name) {
            throw .refused(reason: "The values of the deleted \(name) are still in Keychain: \(failure.description)")
        }
    }

    /// ``endDeletion(of:)`` that gives Keychain's reason when the values stayed.
    private func erasingDeletion(of name: String) async -> ConnectionSecretError? {
        if let pending = deleted.removeValue(forKey: name) { erase(pending, of: name) }
        guard let erasure = erasures[name] else { return nil }
        let failure = await erasure.value
        if erasures[name] == erasure { erasures[name] = nil }
        return failure
    }

    /// Starts erasing the values of a deleted connection whose Undo is over.
    private func erase(_ pending: PendingDeletion, of name: String) {
        pending.forget.cancel()
        guard let config = services?.connections else { return }
        erasures[name] = Task { () -> ConnectionSecretError? in
            do throws(ConnectionSecretError) {
                try await config.secrets.removeAll(of: name)
                return nil
            } catch {
                return error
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
            // The Undo is spent: values left under the name would go to the next connection given it.
            erase(pending, of: name)
            if let failure = await erasingDeletion(of: name) {
                Self.log.error("A deleted connection's values stayed", error: failure)
            }
            throw .refused(reason: error.description)
        }
        await refresh()
        await signIns.readThisMac([name], tellsExpiry: false)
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
        await waitForLeftValues()
        try await endDeletion(of: newName)
        let before = snapshot
        let rename = ConnectionRename(from: name, to: newName)
        app?.connectionsSync?.renamesStarting()
        do throws(ConnectionsConfigError) {
            try await services.connections.rename(name, to: newName)
        } catch {
            app?.connectionsSync?.renamesEnded([])
            throw .refused(reason: error.description)
        }
        app?.connectionsSync?.renamesEnded([rename])
        await apply([rename], from: before, whenRenamed: whenRenamed)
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
            checks[name]?.cancel()
            checks[name] = nil
            listed.remove(name)
            forgetTest(name)
            // A listing that ended carries over. One stopped here will never report, so the new name is still to be
            // listed.
            if let status = statuses.removeValue(forKey: name), status != .connecting {
                statuses[newName] = status
                listed.insert(newName)
            }
            if let offered = tools.removeValue(forKey: name) { tools[newName] = offered }
            hostQuestions[newName] = hostQuestions.removeValue(forKey: name)
            failedCalls[newName] = failedCalls.removeValue(forKey: name)
            toldCalls[newName] = toldCalls.removeValue(forKey: name)
        }
        signIns.renamed(renames)
        let journal = ConnectionCallJournal(folder: services.folder)
        let moves = renames.map { (from: $0.from, to: $0.to) }
        await readingFiles { journal.rename(moves) }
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
            Self.log.error("A renamed change lost who saved it", error: failure)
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
                Self.log.error("An automation kept a renamed connection's old name", error: error)
            }
        }
        return isFollowed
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
        try await changeFolders(whenRenamed: whenRenamed) { config, freeing throws(ConnectionsConfigError) in
            try await config.addFolder(name, moving: connection, freeing: freeing)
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
        try await changeFolders(whenRenamed: whenRenamed) { config, freeing throws(ConnectionsConfigError) in
            try await config.renameFolder(name, to: newName, freeing: freeing)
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
        try await changeFolders(whenRenamed: whenRenamed) { config, freeing throws(ConnectionsConfigError) in
            try await config.removeFolder(name, freeing: freeing)
        }
    }

    /// Moves a connection to the end of a folder, or with `nil` out of folders, last of those outside folders.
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
        try await changeFolders(whenRenamed: whenRenamed) { config, freeing throws(ConnectionsConfigError) in
            try await config.file(connection, in: folder, freeing: freeing)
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
        try await changeFolders(whenRenamed: whenRenamed) { config, freeing throws(ConnectionsConfigError) in
            try await config.move(item, to: place, freeing: freeing)
        }
    }

    private func changeFolders(
        whenRenamed: ([ConnectionRename]) -> Void,
        _ change: (ConnectionsConfig, ConnectionsConfig.NameFreeing) async throws(ConnectionsConfigError)
            -> [ConnectionRename]
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        guard let config = services?.connections else { throw .noSuchAutomation }
        await waitForLeftValues()
        let before = snapshot
        let renames: [ConnectionRename]
        let eraseDeletedValues: ConnectionsConfig.NameFreeing = { [weak self] names throws(ConnectionsConfigError) in
            for name in names {
                if let failure = await self?.erasingDeletion(of: name) { throw .secrets(failure) }
            }
        }
        app?.connectionsSync?.renamesStarting()
        do throws(ConnectionsConfigError) {
            renames = try await change(config, eraseDeletedValues)
        } catch {
            app?.connectionsSync?.renamesEnded([])
            throw .refused(reason: error.description)
        }
        app?.connectionsSync?.renamesEnded(renames)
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

    /// Binds a folder to the agents of projects, from the next call of an agent and the next run on; a
    /// run under way ends with what it started with, and an agent gets a secret when it starts.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - binding: Its projects, by folder.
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

    /// Binds a connection to the agents of projects beside its folder's, as ``bind(folder:to:notifying:)``.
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

    /// A connection the user adds, with the values they typed for it by `${NAME}`.
    package struct Addition: Sendable {
        package var connection: Connection
        package var values: [String: String]

        package init(_ connection: Connection, values: [String: String] = [:]) {
            self.connection = connection
            self.values = values
        }

        /// An SSH server with the key the user pasted, `nil` for a key in a file, and the passphrase, empty for none.
        package static func ssh(_ connection: Connection, key: String?, passphrase: String) -> Addition {
            Addition(connection, values: ConnectionsStore.sshValues(key: key, passphrase: passphrase))
        }
    }

    private static func sshValues(key: String?, passphrase: String) -> [String: String] {
        var values: [String: String] = [:]
        if let key { values[ConnectionSecrets.sshKeyName] = key }
        if !passphrase.isEmpty { values[ConnectionSecrets.sshPassphraseName] = passphrase }
        return values
    }

    /// Adds new connections with the values the user typed, as one step: Keychain keeps them only with the settings.
    ///
    /// `isWanted` is asked before anything is written and again once Keychain answered, which may take a dialog: a
    /// form closed meanwhile takes every value back, as does a save that fails, and Keychain holds what it held. Those
    /// a sign-in may serve are tested at once (``testSignInServer(_:)``).
    ///
    /// - Parameters:
    ///   - additions: The connections, under names nothing has.
    ///   - isWanted: Whether the user still wants them.
    /// - Returns: Whether they were added; `false` when the user gave up before the save.
    /// - Throws: `AutomationActionError`.
    package func add(_ additions: [Addition], while isWanted: () -> Bool) async throws(AutomationActionError) -> Bool {
        guard let config = services?.connections else { throw .noSuchAutomation }
        await waitForLeftValues()
        guard isWanted() else { return false }
        let names = additions.map(\.connection.name)
        // Values are written before the settings: those of a connection that has the name would be overwritten.
        let current = await config.snapshot()
        if let taken = names.first(where: { current.entry(named: $0) != nil }) {
            throw .refused(reason: ConnectionsConfigError.nameTaken(taken).description)
        }
        for name in names { try await endDeletion(of: name) }
        try await writeValues(of: additions, config: config)
        guard isWanted() else {
            await takeBackValues(of: names, config: config)
            return false
        }
        for (index, addition) in additions.enumerated() {
            do throws(AutomationActionError) {
                try await save(addition.connection, replacing: nil)
            } catch {
                await takeBackValues(of: Array(names[index...]), config: config)
                throw error
            }
        }
        if additions.contains(where: { !$0.values.isEmpty }) { app?.connectionsSync?.connectionsChanged() }
        names.forEach(testSignInServer)
        return true
    }

    /// Writes the values of `additions`; when Keychain refuses one, takes back those written.
    private func writeValues(of additions: [Addition], config: ConnectionsConfig) async throws(AutomationActionError) {
        do throws(ConnectionSecretError) {
            for addition in additions {
                for (secret, value) in addition.values.sorted(by: { $0.key < $1.key }) {
                    try await config.secrets.set(value, for: secret, in: addition.connection.name)
                }
            }
        } catch {
            await takeBackValues(of: additions.map(\.connection.name), config: config)
            throw .refused(reason: error.description)
        }
    }

    /// Removes every value of connections that were never added: nothing else has their names.
    private func takeBackValues(of names: [String], config: ConnectionsConfig) async {
        for name in names {
            do throws(ConnectionSecretError) {
                try await config.secrets.removeAll(of: name)
            } catch {
                // The next start removes values no connection names.
                Self.log.error("Values of a connection not added stayed", error: error)
            }
        }
    }

    /// Gives an SSH connection a new key, as one step: Keychain keeps it only with the settings that use it.
    ///
    /// `isWanted` is asked before anything is written and again once Keychain answered: a form closed meanwhile, or a
    /// save that fails, puts back the values the connection had.
    ///
    /// - Parameters:
    ///   - key: The pasted private key, `nil` for a key in a file.
    ///   - passphrase: The passphrase; empty when the key has none.
    ///   - connection: The settings with the new key.
    ///   - shown: What the form showed for that name.
    ///   - isWanted: Whether the user still wants the change.
    /// - Returns: Whether it was saved; `false` when the user gave up before the save.
    /// - Throws: `AutomationActionError`.
    package func changeKey(
        _ key: String?,
        passphrase: String,
        of connection: Connection,
        replacing shown: Connection?,
        while isWanted: () -> Bool
    ) async throws(AutomationActionError) -> Bool {
        guard let config = services?.connections else { throw .noSuchAutomation }
        guard isWanted() else { return false }
        let name = connection.name
        let values = Self.sshValues(key: key, passphrase: passphrase)
        let before: [String: String]
        do throws(KeychainError) {
            before = try await config.secrets.values(of: Array(values.keys), in: name, asking: true)
        } catch {
            throw .refused(reason: error.description)
        }
        do throws(ConnectionSecretError) {
            for (secret, value) in values.sorted(by: { $0.key < $1.key }) {
                try await config.secrets.set(value, for: secret, in: name)
            }
        } catch {
            await putBack(before, of: Array(values.keys), in: name, config: config)
            throw .refused(reason: error.description)
        }
        guard isWanted() else {
            await putBack(before, of: Array(values.keys), in: name, config: config)
            return false
        }
        do throws(AutomationActionError) {
            try await save(connection, replacing: shown)
        } catch {
            await putBack(before, of: Array(values.keys), in: name, config: config)
            throw error
        }
        // What a test found was about the key before.
        forgetTest(name)
        return true
    }

    /// Gives `secrets` of `connection` the values they had, removing those that had none.
    private func putBack(
        _ before: [String: String],
        of secrets: [String],
        in connection: String,
        config: ConnectionsConfig
    ) async {
        do throws(ConnectionSecretError) {
            for secret in secrets {
                if let value = before[secret] {
                    try await config.secrets.set(value, for: secret, in: connection)
                } else {
                    try await config.secrets.remove(secret, in: connection)
                }
            }
        } catch {
            Self.log.error("A key the user gave up on stayed", error: error)
        }
    }

    /// Keeps a value the user typed, in Keychain.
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

    /// Adds what the user chose in Import: values go to Keychain first; one a sign-in may serve is tested at once.
    ///
    /// - Parameter imported: A connection and its values from ``importOffer()``.
    /// - Throws: `AutomationActionError`.
    package func add(_ imported: ImportedConnection) async throws(AutomationActionError) {
        guard let config = services?.connections else { throw .noSuchAutomation }
        await waitForLeftValues()
        try await endDeletion(of: imported.connection.name)
        do throws(ConnectionsConfigError) {
            try await config.add(imported)
        } catch {
            throw .refused(reason: error.description)
        }
        await refresh()
        testSignInServer(imported.connection.name)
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

    /// Trusts the key the user was asked about, and only it, then tests the connection again.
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
        test(name)
    }

    /// Takes the user's no to the question about a host: the test of a first connection ends here, a changed key
    /// keeps asking.
    package func declineHost(of name: String) {
        guard let question = hostQuestions[name], question.was == nil else { return }
        hostQuestions[name] = nil
        testRuns.removeValue(forKey: name)?.cancel()
        tests[name] = .failed(.notTrusted)
    }

    /// The private keys in `~/.ssh`, for choosing one.
    package func keyFiles() async -> [SSHKeyFile] {
        guard let services else { return [] }
        return await SSHKeyFiles.list(home: services.home)
    }
}
