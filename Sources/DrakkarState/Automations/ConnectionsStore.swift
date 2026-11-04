import DrakkarCore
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

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let adapters: AgentAdapterSet
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let watcher: any FileWatcher
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    /// Connections deleted whose Undo still works, by name.
    @ObservationIgnored private var deleted: [String: PendingDeletion] = [:]
    @ObservationIgnored private var reads = 0

    private struct PendingDeletion {
        var entry: ConnectionEntry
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

    /// The automations with a tool of the connection on, or taking its secret, by their names.
    package func automations(using name: String) -> [String] {
        let prefix = "\(name)."
        return (app?.automations.entries ?? []).compactMap { entry in
            guard let automation = entry.automation else { return nil }
            let uses = automation.secretFrom == name || automation.tools.contains { $0.hasPrefix(prefix) }
            return uses ? automation.name : nil
        }
    }

    /// True when the tool gets the warning next to its checkbox: by its name, it runs commands.
    package func runsCommands(tool name: String) -> Bool {
        ConnectionToolWarning.runsCommands(name)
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
        await refresh()
        // The data folder holds much else: only the one file an agent or an editor changes counts.
        let suffix = "/\(ConnectionsConfig.fileName)"
        let events = watcher.changes(under: services.folder.url, latency: .seconds(1))
        watching = Task { [weak self] in
            for await batch in events where batch.contains(where: { $0.path.hasSuffix(suffix) }) {
                await self?.refresh()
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
        guard let config = services?.connections else { return }
        reads += 1
        let current = reads
        let read = await config.snapshot()
        guard current == reads else { return }
        snapshot = read
    }

    // MARK: - Checks

    /// Talks to a server through its last allowed config: `connecting…`, then the result.
    ///
    /// A plain secret or an SSH connection has no server to talk to. A check running for the same connection stops
    /// first.
    ///
    /// - Parameter name: The connection.
    package func check(_ name: String) {
        guard let services, let kind = (entry(named: name)?.allowed ?? entry(named: name)?.current)?.kind else { return }
        switch kind {
        case .secret, .ssh: return
        case .mcpStdio, .mcpHTTP: break
        }
        checks[name]?.cancel()
        let updates = services.connections.statuses(ofConnectionNamed: name, client: services.client)
        checks[name] = Task { [weak self] in
            for await status in updates {
                self?.statuses[name] = status
            }
        }
    }

    /// Talks to every server, as when the page opens.
    package func checkAll() {
        for entry in snapshot.entries { check(entry.name) }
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
        await refresh()
        if result == .allowed { check(connection.name) }
        return result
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
        check(name)
    }

    /// Deletes a connection, offering Undo; its values stay in Keychain for as long as that works.
    ///
    /// - Parameter name: The connection.
    /// - Returns: The automations it stopped, by name.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func delete(_ name: String) async throws(AutomationActionError) -> [String] {
        guard let config = services?.connections, let entry = entry(named: name) else { throw .noSuchAutomation }
        let stopped = automations(using: name)
        do throws(ConnectionsConfigError) {
            try await config.remove(name)
        } catch {
            throw .refused(reason: error.description)
        }
        deleted[name]?.forget.cancel()
        deleted[name] = PendingDeletion(entry: entry, forget: forgetValues(of: name, config: config))
        statuses[name] = nil
        await refresh()
        let until = (app?.noticeCenter.now ?? .now) + Self.undoWindow
        app?.noticeCenter.post(
            .automation(.connectionDeleted(name: name, stopped: stopped)),
            category: nil,
            in: .settings,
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

    /// Undo of ``delete(_:)``: what was allowed comes back allowed.
    ///
    /// - Parameter name: The connection.
    /// - Throws: `AutomationActionError`; a name taken in the meantime changes nothing.
    package func undoDelete(_ name: String) async throws(AutomationActionError) {
        guard let config = services?.connections, let pending = deleted[name],
            let connection = pending.entry.current ?? pending.entry.allowed
        else { throw .noSuchAutomation }
        pending.forget.cancel()
        deleted[name] = nil
        do throws(ConnectionsConfigError) {
            _ = try await config.saveFromForm(connection, replacing: nil)
        } catch {
            throw .refused(reason: error.description)
        }
        await refresh()
        check(name)
    }

    /// Renames a connection with its values, keeping whether it was allowed.
    ///
    /// - Throws: `AutomationActionError`, such as a name that's taken.
    package func rename(_ name: String, to newName: String) async throws(AutomationActionError) {
        guard let config = services?.connections else { throw .noSuchAutomation }
        do throws(ConnectionsConfigError) {
            try await config.rename(name, to: newName)
        } catch {
            throw .refused(reason: error.description)
        }
        checks[name]?.cancel()
        checks[name] = nil
        if let status = statuses.removeValue(forKey: name) { statuses[newName] = status }
        await refresh()
    }

    // MARK: - Secrets

    /// Keeps a value the user typed, in Keychain; the connection is talked to again.
    ///
    /// - Parameters:
    ///   - value: The value, which goes nowhere else.
    ///   - secret: Its `${NAME}`.
    ///   - connection: The connection.
    /// - Throws: `AutomationActionError.refused`, with why Keychain took no value.
    package func setValue(_ value: String, for secret: String, in connection: String) async
        throws(AutomationActionError)
    {
        guard let config = services?.connections else { throw .noSuchAutomation }
        do throws(ConnectionSecretError) {
            try await config.secrets.set(value, for: secret, in: connection)
        } catch {
            throw .refused(reason: error.description)
        }
        check(connection)
    }

    // MARK: - Import

    /// The word for where Import reads, such as `Claude`; `nil` when the agent keeps no servers of the user's.
    package var importSource: String? {
        let adapter = adapters.defaultAgent
        return adapter.connectionsFile(environment: environment, home: services?.home ?? URL(filePath: "/")) == nil
            ? nil : adapter.kind.productName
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
        let taken = Set(snapshot.entries.map(\.name))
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
}
