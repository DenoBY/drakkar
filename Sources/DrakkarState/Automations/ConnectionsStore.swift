import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// The connections as the app sees them, read and changed through this Mac's engine.
///
/// Reads them again as the engine tells a change, whoever made it; values only go to the engine and never reach this
/// store's state, which knows of a secret only whether it is set. Without ``AutomationServices`` it stays empty and
/// refuses every change.
@Observable
package final class ConnectionsStore {
    /// How long a deleted connection's values stay in Keychain, for its Undo.
    package static let undoWindow = RemovedConnection.undoWindow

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
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var testRuns: [String: Task<Void, Never>] = [:]
    /// The MCP servers whose tools were listed since the app started, which ``listToolsOnce()`` leaves alone.
    @ObservationIgnored private var listed: Set<String> = []
    /// The start of the run of failed calls of each connection a notice told of: one notice until a call gets through.
    @ObservationIgnored private var toldCalls: [String: Date] = [:]
    /// The last call of each connection, as this Mac's journal of calls holds it.
    @ObservationIgnored private(set) var calls: [String: ConnectionCallRecord] = [:]
    /// True once the journal of calls was read: failures from before then are shown, not told.
    @ObservationIgnored private(set) var callsRead = false
    @ObservationIgnored private var callReads = 0
    /// When the store was made, in the whole seconds of the journal of calls: a server's call that ended before it is
    /// shown, not told.
    @ObservationIgnored private let madeAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    /// The connections whose older calls of a server go into the journal now: this Mac's engine may tell them before
    /// the journal answers, and they are shown, not told.
    @ObservationIgnored private var quietCalls: Set<String> = []
    /// When the Undo of each deleted connection whose Undo works ends, by name, as the engine told.
    @ObservationIgnored private var deleting: [String: Date] = [:]
    /// What the servers got as of the last read; a read that changes it syncs them.
    @ObservationIgnored private var lastSynced: SyncedPart?
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var applied = 0
    /// True once the files were read: until then no connection is known to be missing.
    private var isRead = false

    private static let log = DrakkarLog(.automations)

    /// Creates the store; nothing is read until ``start()``.
    init(services: AutomationServices?, adapters: AgentAdapterSet, environment: [String: String]) {
        self.services = services
        self.adapters = adapters
        self.environment = environment
        signIns = ConnectionSignInsStore(services: services)
        signIns.connections = self
    }

    /// The connections of this Mac's engine; `nil` without automations.
    private var book: HostConnectionBook? {
        guard services != nil, let client = app?.machines.thisMac.client else { return nil }
        return HostConnectionBook(client: client)
    }

    /// Runs a call of the engine, its refusal in the words the page shows.
    private func calling<Value>(_ call: () async throws(HostError) -> Value) async throws(AutomationActionError)
        -> Value
    {
        do throws(HostError) {
            return try await call()
        } catch {
            throw .refused(reason: ErrorText.of(error))
        }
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

    /// The plain secrets the agents of `target` start with, by variable, as ``MacConnectionsBook`` gives them.
    ///
    /// - Parameter target: The project, by root, or Scratch.
    /// - Returns: The values by variable.
    package func agentEnvironment(for target: ConnectionTarget) async -> [String: String] {
        guard let config = services?.connections else { return [:] }
        return await MacConnectionsBook.environment(for: target, in: snapshot, secrets: config.secrets)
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
    /// - Throws: `AutomationActionError.refused` when Keychain can't tell.
    package func hasValue(_ secret: String, in connection: String) async throws(AutomationActionError) -> Bool {
        guard let book else { return false }
        let set = try await calling { () async throws(HostError) in try await book.secretsSet([connection: [secret]]) }
        guard let hasValue = set[connection]?[secret] else {
            throw .refused(reason: "Keychain can't tell whether \(secret) has a value.")
        }
        return hasValue
    }

    // MARK: - Start and stop

    /// Reads the connections and starts following the engine's word on their changes; a server is only talked to when
    /// the user tests it (``test(_:)``) or an automation's Tools lists what it offers.
    func start() async {
        guard services != nil, following == nil, let client = app?.machines.thisMac.client else { return }
        let own = client.connectionID.uuidString
        let deliveries = client.follow([.connectionBook], afterLag: .fromSnapshots)
        following = Task { [weak self] in
            for await delivery in deliveries {
                await self?.take(delivery, own: own)
            }
        }
        await refresh()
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

    /// Stops following the engine, every listing and every test.
    func stop() {
        following?.cancel()
        following = nil
        checks.values.forEach { $0.cancel() }
        checks = [:]
        testRuns.values.forEach { $0.cancel() }
        testRuns = [:]
        signIns.stop()
    }

    /// Reads the connections again.
    package func refresh() async {
        guard let book else { return }
        reads += 1
        let current = reads
        let view: ConnectionBookView
        do throws(HostError) {
            view = try await book.view()
        } catch {
            Self.log.error("The connections were not read", error: error)
            return
        }
        // Only an older read gives way: whoever awaits this one acts on the snapshot right after, so it must hold
        // what they just wrote even while a newer read, such as an event's, is still under way.
        guard current > applied else { return }
        applied = current
        let read = view.snapshot
        let synced = SyncedPart(read)
        snapshot = read
        if view.authors != authors { authors = view.authors }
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

    /// Takes what the engine tells of the connections: a change by another client or an agent is read again, its new
    /// names followed first, and a delete offers its Undo in a notice; this store's own changes it already took.
    private func take(_ delivery: EventDelivery, own: String) async {
        switch delivery {
        case .snapshot(_, let snapshots):
            let state = snapshots.first { $0.topic == .connectionBook }
                .flatMap { try? $0.payload.decode(ConnectionBookSnapshot.self) }
            deleting = Dictionary((state?.deleting ?? []).map { ($0.name, $0.until.date) }) { first, _ in first }
            await refresh()
        case .event(let event):
            switch event.body {
            case .connectionsChanged(let change):
                guard change.origin != own else { return }
                guard !change.renames.isEmpty else { return await refresh() }
                // The servers get the new names before the read that holds them syncs them, or their sign-ins go.
                app?.connectionsSync?.renamesStarting()
                app?.connectionsSync?.renamesEnded(change.renames)
                await apply(change.renames)
            case .connectionDeleted(let deletion):
                deleting[event.key] = deletion.until.date
                guard deletion.origin != own else { return }
                let stopped = users(of: event.key).map(\.name)
                forgetDeleted(event.key)
                await refresh()
                tellDeleted(event.key, stopped: stopped, until: deletion.until.date)
            case .connectionDeleteEnded(let end):
                deleting[event.key] = nil
                if end.undone { await refresh() }
            default:
                break
            }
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
                // A cancelled listing's place may be another's by now.
                guard !Task.isCancelled else { return }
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
        let hosts = services.knownHosts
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
            let runner = services.sshRunner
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
            await finish(name, .failed(Self.refusal(ErrorText.of(error))))
            return
        }
        let result = await services.client.test(resolved)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let listed):
            note(.connected(tools: listed), of: name)
            await finish(name, .passed(.started(tools: listed.count)))
        case .failure(let failure):
            await finish(name, .failed(failure))
        }
    }

    /// Shows what a test found; one that got through ends the failed last call, and the next failure is told again.
    private func finish(_ name: String, _ outcome: ConnectionTestState) async {
        tests[name] = outcome
        testRuns[name] = nil
        if case .failed(let failure) = outcome, failure.cause == .needsSignIn {
            await signIns.readThisMac([name], tellsExpiry: false)
        }
        guard case .passed = outcome, let book else { return }
        let call = ConnectionCallRecord(at: Date(), failure: nil, caller: Self.testCaller)
        do throws(HostError) {
            let kept = try await book.noteCalls([name: call], madeOn: nil)
            await takeCalls(kept)
        } catch {
            Self.log.error("A test that got through was not noted", error: error)
        }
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
            case .refused, .notSSH, .cancelled, .local: return .failed(refusal(ErrorText.of(error)))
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
                    var shown = failure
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
        let hosts = services.knownHosts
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
            let runner = services.sshRunner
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
            throw .refused(reason: "Couldn't save: \(ErrorText.of(error))")
        }
    }

    // MARK: - Calls

    /// Takes how calls of connections went, as this Mac's engine tells them from its journal of calls: a failure the
    /// user was not told of yet gets its notice, once until a call or a test gets through.
    ///
    /// Failures of the first whole journal are shown in their cards, not told: the app may have been closed for days.
    ///
    /// - Parameter batch: The calls; a whole one is the last call of every connection.
    func takeCalls(_ batch: ConnectionCallBatch) async {
        guard services != nil else { return }
        var records = batch.isWhole ? [:] : calls
        for news in batch.news {
            records[news.connection] = news.record(after: records[news.connection])
        }
        await noteCalls(records, tells: callsRead)
    }

    /// Takes the calls a journal kept after noting them.
    private func takeCalls(_ kept: [String: ConnectionCallRecord]) async {
        var records = calls
        for (name, record) in kept {
            // As the engine tells it: a failure it tells next is the same run.
            records[name] = ConnectionCallNews(connection: name, record: record).record(after: nil)
        }
        await noteCalls(records, tells: callsRead)
    }

    private func noteCalls(_ records: [String: ConnectionCallRecord], tells: Bool) async {
        callReads += 1
        let current = callReads
        calls = records
        callsRead = true
        let failing = records.filter { $0.value.failure != nil && entry(named: $0.key) != nil }
        // A call that met a server asking for a sign-in may have found this Mac's expired: it is told as that.
        let askedForSignIn = failing.filter { name, record in
            record.failure?.cause == .needsSignIn && failedCalls[name] != record
        }
        if !askedForSignIn.isEmpty {
            await signIns.readThisMac(askedForSignIn.keys.sorted(), tellsExpiry: tells)
            // Re-check after await: a newer batch holds what was written since.
            guard current == callReads else { return }
        }
        for (name, record) in failing.sorted(by: { $0.key < $1.key }) where toldCalls[name] != record.failingSince {
            toldCalls[name] = record.failingSince
            guard tells, !quietCalls.contains(name), let failure = record.failure else { continue }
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
        let known = calls.filter { entry(named: $0.key) != nil }
        guard !known.isEmpty, let book else { return }
        let older = Set(known.filter { $0.value.failure != nil && $0.value.at < madeAt }.keys)
        quietCalls.formUnion(older)
        defer { quietCalls.subtract(older) }
        let kept: [String: ConnectionCallRecord]
        do throws(HostError) {
            kept = try await book.noteCalls(known, madeOn: server)
        } catch {
            Self.log.error("A server's calls were not noted", error: error)
            return
        }
        for (name, record) in kept where record.failure != nil && record.at < madeAt {
            toldCalls[name] = ConnectionCallNews(connection: name, record: record).record(after: nil).failingSince
        }
        await takeCalls(kept)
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
        guard let book else { throw .noSuchAutomation }
        let result = try await calling { () async throws(HostError) in try await book.save(connection, replacing: shown)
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
    ///   - asNew: Whether it adds a connection: one of its name saved meanwhile is refused, not changed.
    /// - Returns: The row after the save.
    /// - Throws: `AutomationActionError`.
    func propose(
        _ connection: Connection,
        by author: AgentChangeAuthor,
        asNew: Bool = false
    ) async throws(AutomationActionError) -> ConnectionEntry? {
        guard let services else { throw .noSuchAutomation }
        let before = entry(named: connection.name)?.current
        do throws(ConnectionsConfigError) {
            try await services.connections.propose(connection, asNew: asNew)
        } catch {
            throw .refused(reason: ErrorText.of(error))
        }
        // The same settings again: whatever waits was not this agent's doing.
        if before != connection {
            let known = Set(snapshot.entries.map(\.name)).union([connection.name])
            let log = services.agentChanges
            do throws(AutomationStoreError) {
                try await log.noteSave(of: connection, by: author, known: known)
            } catch {
                Self.log.error("Who saved a change was not noted", error: error)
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
        guard let book else { throw .noSuchAutomation }
        do throws(HostError) {
            try await book.allow(name, shown: shown)
        } catch {
            await refresh()
            throw .refused(reason: ErrorText.of(error))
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
        guard let book, entry(named: name) != nil else { throw .noSuchAutomation }
        let stopped = users(of: name).map(\.name)
        let until = try await calling { () async throws(HostError) in try await book.delete(name) }
        deleting[name] = until
        forgetDeleted(name)
        await refresh()
        tellDeleted(name, stopped: stopped, until: until)
        return stopped
    }

    /// Forgets what goes by the name of a deleted connection: a listing or a test under way would write the status of
    /// a name that is gone.
    private func forgetDeleted(_ name: String) {
        checks[name]?.cancel()
        checks[name] = nil
        forgetTest(name)
        statuses[name] = nil
        tools[name] = nil
        hostQuestions[name] = nil
        listed.remove(name)
        calls[name] = nil
        failedCalls[name] = nil
        toldCalls[name] = nil
        signIns.forget(name)
    }

    /// Offers the Undo of a deleted connection in a notice, which comes where the user is: an agent deletes one with
    /// Settings closed.
    private func tellDeleted(_ name: String, stopped: [String], until: Date) {
        guard let app else { return }
        app.noticeCenter.post(
            .automation(.connectionDeleted(name: name, stopped: stopped)),
            category: nil,
            in: app.isSettingsInFront ? .settings : app.appNoticeWindow,
            actionsLastUntil: app.noticeCenter.now + .seconds(max(0, until.timeIntervalSinceNow))
        )
    }

    /// True while the Undo of a deleted connection works.
    package func canUndoDelete(_ name: String) -> Bool {
        deleting[name] != nil
    }

    /// Undo of ``delete(_:)``: what was allowed comes back allowed, what waited for Allow goes on waiting.
    ///
    /// - Parameter name: The connection.
    /// - Throws: `AutomationActionError`; a name taken in the meantime changes nothing.
    package func undoDelete(_ name: String) async throws(AutomationActionError) {
        guard let book, deleting[name] != nil else { throw .noSuchAutomation }
        deleting[name] = nil
        do throws(HostError) {
            try await book.undoDelete(name)
        } catch {
            await refresh()
            throw .refused(reason: ErrorText.of(error))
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
        _ = try await relocate(
            whenRenamed: { _ in whenRenamed() },
            { book async throws(HostError) in try await book.rename(name, to: newName) }
        )
    }

    /// Makes what goes by a connection's name follow the new names a change gave.
    ///
    /// - Parameters:
    ///   - renames: The new names.
    ///   - whenRenamed: Runs as the list first holds the new names, before the automations that use them follow.
    private func apply(_ renames: [ConnectionRename], whenRenamed: () -> Void = {}) async {
        for rename in renames {
            let name = rename.from
            let newName = rename.to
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
            calls[newName] = calls.removeValue(forKey: name)
            failedCalls[newName] = failedCalls.removeValue(forKey: name)
            toldCalls[newName] = toldCalls.removeValue(forKey: name)
        }
        signIns.renamed(renames)
        await refresh()
        whenRenamed()
        await followRenames(renames)
    }

    /// Keeps the automations that use renamed connections working: their tools and secret go by the full names.
    private func followRenames(_ renames: [ConnectionRename]) async {
        guard let automations = app?.automations, !renames.isEmpty else { return }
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
                Self.log.error("An automation kept a renamed connection's old name", error: error)
            }
        }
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
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.addFolder(name, moving: connection)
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
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.renameFolder(name, to: newName)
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
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.deleteFolder(name)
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
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.file(connection, in: folder)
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
        try await relocate(whenRenamed: whenRenamed) { book async throws(HostError) in
            try await book.move(item, to: place)
        }
    }

    /// Runs a change that may give connections new names, the servers' syncs waiting for them, then makes what goes by
    /// a connection's name follow.
    private func relocate(
        whenRenamed: ([ConnectionRename]) -> Void,
        _ change: (HostConnectionBook) async throws(HostError) -> [ConnectionRename]
    ) async throws(AutomationActionError) -> [ConnectionRename] {
        guard let book else { throw .noSuchAutomation }
        let renames: [ConnectionRename]
        app?.connectionsSync?.renamesStarting()
        do throws(HostError) {
            renames = try await change(book)
        } catch {
            app?.connectionsSync?.renamesEnded([])
            throw .refused(reason: ErrorText.of(error))
        }
        app?.connectionsSync?.renamesEnded(renames)
        await apply(renames) { whenRenamed(renames) }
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
        guard let book else { throw .noSuchAutomation }
        let was = self.binding(of: target)
        let stopped = automations(stoppedBy: binding, of: target).map(\.name)
        let item: ConnectionListItem =
            switch target {
            case .folder(let name): .folder(name)
            case .connection(let name): .connection(name)
            }
        try await calling { () async throws(HostError) in try await book.bind(item, to: binding) }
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
        if let key { values[SSHServer.keySecretName] = key }
        if !passphrase.isEmpty { values[SSHServer.passphraseSecretName] = passphrase }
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
        guard let book else { throw .noSuchAutomation }
        guard isWanted() else { return false }
        let staged = additions.map {
            ConnectionAddition(connection: $0.connection, values: SecretValue.wrapping($0.values))
        }
        let staging = try await calling { () async throws(HostError) in try await book.stage(staged) }
        guard try await commit(staging, while: isWanted) else { return false }
        if additions.contains(where: { !$0.values.isEmpty }) { app?.connectionsSync?.connectionsChanged() }
        additions.map(\.connection.name).forEach(testSignInServer)
        return true
    }

    /// Saves what `staging` wrote the values of, unless the user gave up meanwhile: then the engine takes them back.
    ///
    /// - Returns: Whether it was saved.
    private func commit(_ staging: ConnectionStaging, while isWanted: () -> Bool) async throws(AutomationActionError)
        -> Bool
    {
        guard let book else { throw .noSuchAutomation }
        guard isWanted() else {
            do throws(HostError) {
                try await book.takeBack(staging)
            } catch {
                // The engine takes them back by itself once the staging outlives its time.
                Self.log.error("A form's values were not taken back", error: error)
            }
            return false
        }
        do throws(HostError) {
            try await book.commit(staging)
        } catch {
            await refresh()
            throw .refused(reason: ErrorText.of(error))
        }
        await refresh()
        return true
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
        guard let book else { throw .noSuchAutomation }
        guard isWanted() else { return false }
        let values = SecretValue.wrapping(Self.sshValues(key: key, passphrase: passphrase))
        let staging = try await calling { () async throws(HostError) in
            try await book.stageKey(values, of: connection, replacing: shown)
        }
        guard try await commit(staging, while: isWanted) else { return false }
        // What a test found was about the key before.
        forgetTest(connection.name)
        return true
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
        guard let book else { throw .noSuchAutomation }
        try await calling { () async throws(HostError) in
            try await book.setValues([secret: SecretValue(value)], in: connection)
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
        guard let book else { throw .noSuchAutomation }
        let values = SecretValue.wrapping(Self.sshValues(key: key, passphrase: passphrase))
        guard !values.isEmpty else { return }
        try await calling { () async throws(HostError) in try await book.setValues(values, in: connection) }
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
        let home = PathKey.plain(services?.home ?? URL(filePath: "/"))
        return PathKey.tilde(path, home: home)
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
        guard let book else { throw .noSuchAutomation }
        let values = SecretValue.wrapping(imported.secrets.values)
        try await calling { () async throws(HostError) in
            try await book.importConnection(imported.connection, values: values)
        }
        await refresh()
        testSignInServer(imported.connection.name)
    }

    // MARK: - SSH

    private var knownHosts: SSHKnownHosts? {
        services?.knownHosts
    }

    /// True when the user already trusted the server's key.
    package func isHostConfirmed(_ server: SSHServer) async -> Bool {
        guard let knownHosts else { return false }
        return await readingFiles { knownHosts.isConfirmed(server) }
    }

    /// Trusts keys the user looked at.
    ///
    /// - Throws: `AutomationActionError.refused` when the file can't be written.
    package func confirmHost(_ keys: [SSHHostKey]) throws(AutomationActionError) {
        do throws(PersistenceError) {
            try knownHosts?.confirm(keys)
        } catch {
            throw .refused(reason: "Couldn't save: \(ErrorText.of(error))")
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
            throw .refused(reason: "Couldn't save: \(ErrorText.of(error))")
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
