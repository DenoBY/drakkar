import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The tests of connections the user asked for, of a saved one or of what a form holds, and the SSH hosts they ask
/// about.
@Observable
package final class ConnectionTester {
    /// The user's tests, by connection, while a card shows them: only Test connection starts one.
    package private(set) var states: [String: ConnectionTestState] = [:]
    /// What the user is asked about SSH hosts, by connection.
    package private(set) var hostQuestions: [String: SSHHostQuestion] = [:]

    @ObservationIgnored weak var list: (any ConnectionList)?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let listings: ConnectionListings
    @ObservationIgnored private let callLog: ConnectionCallLog
    @ObservationIgnored private let signIns: ConnectionSignInsStore
    @ObservationIgnored private var testRuns: [String: Task<Void, Never>] = [:]

    init(
        services: AutomationServices?,
        listings: ConnectionListings,
        callLog: ConnectionCallLog,
        signIns: ConnectionSignInsStore
    ) {
        self.services = services
        self.listings = listings
        self.callLog = callLog
        self.signIns = signIns
    }

    /// Tests a connection as the user asked: `running`, then what it found, which its card shows.
    ///
    /// It tests what runs, the last allowed config; a test of the same connection under way stops first. An SSH host
    /// nobody trusted yet puts its key to the user before the test goes on. A test that gets through ends a failed
    /// last call.
    ///
    /// - Parameter name: The connection.
    package func test(_ name: String) {
        guard let services, let entry = list?.entry(named: name) else { return }
        testRuns.removeValue(forKey: name)?.cancel()
        guard let connection = entry.allowed else {
            states[name] = .failed(Self.waitsForAllow)
            return
        }
        switch connection.kind {
        case .secret:
            states[name] = nil
        case .ssh(let server):
            states[name] = .running
            if hostQuestions[name]?.was == nil { hostQuestions[name] = nil }
            testRuns[name] = Task { [weak self] in await self?.testHost(name, server: server, services: services) }
        case .mcpStdio, .mcpHTTP:
            states[name] = .running
            testRuns[name] = Task { [weak self] in
                await self?.testServer(name, connection: connection, services: services)
            }
        }
    }

    /// Tests an HTTP MCP server without a key of its own, as Test would, once the user added or allowed it.
    ///
    /// One that asks for a sign-in shows SIGN-IN at once. A test under way goes on alone.
    func testIfSignInServes(_ name: String) {
        guard testRuns[name] == nil, ConnectionSignInsStore.signInServer(of: list?.entry(named: name)) != nil else {
            return
        }
        test(name)
    }

    /// Forgets the test of `name`, as its card goes or a field it tests changes; one under way stops.
    package func forget(_ name: String) {
        testRuns.removeValue(forKey: name)?.cancel()
        states[name] = nil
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
            listings.note(.connected(tools: listed), of: name)
            await finish(name, .passed(.started(tools: listed.count)))
        case .failure(let failure):
            await finish(name, .failed(failure))
        }
    }

    /// Shows what a test found; one that got through ends the failed last call, and the next failure is told again.
    private func finish(_ name: String, _ outcome: ConnectionTestState) async {
        states[name] = outcome
        testRuns[name] = nil
        if case .failed(let failure) = outcome, failure.cause == .needsSignIn {
            await signIns.readThisMac([name], tellsExpiry: false)
        }
        guard case .passed = outcome else { return }
        await callLog.notePassedTest(of: name)
    }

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

    // MARK: - SSH hosts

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
        states[name] = .failed(.notTrusted)
    }

    /// The private keys in `~/.ssh`, for choosing one.
    package func keyFiles() async -> [SSHKeyFile] {
        guard let services else { return [] }
        return await SSHKeyFiles.list(home: services.home)
    }

    // MARK: - States to show

    /// Shows the question about an SSH host as if a test had asked it, for a screen with no host to ask.
    package func show(_ question: SSHHostQuestion, of name: String) {
        hostQuestions[name] = question
    }

    /// Shows `test` as if the user's test had come to it, for a screen with no server to test.
    package func show(_ test: ConnectionTestState, of name: String) {
        testRuns.removeValue(forKey: name)?.cancel()
        states[name] = test
    }

    // MARK: - The list's changes

    func deleted(_ name: String) {
        forget(name)
        hostQuestions[name] = nil
    }

    func rename(_ name: String, to newName: String) {
        forget(name)
        hostQuestions[newName] = hostQuestions.removeValue(forKey: name)
    }

    func stop() {
        testRuns.values.forEach { $0.cancel() }
        testRuns = [:]
    }
}
