import DrakkarCore
import DrakkarModel
import Foundation

/// What the dialogs of Settings › Connections do once answered: the connections they add and the keys and values they
/// keep, with what the page shows after.
package final class ConnectionDialogActions {
    /// What a notice tells after an action of a dialog.
    package struct Note: Sendable, Hashable {
        package var title: String
        package var detail: String

        package init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    private static let noticeOfTools = "Turn on the tools you want in an automation’s Tools tab."
    private static let log = DrakkarLog(.automations)

    private let store: ConnectionsStore
    private let state: ConnectionsPageState
    /// What checks a key's file on a server, `nil` while nothing does: then the path is kept unchecked.
    private let machineKeys: () -> (any MachineKeyChecking)?

    /// - Parameters:
    ///   - store: The connections.
    ///   - state: What the page shows.
    ///   - machineKeys: What checks a key's file on a server, `nil` while nothing does: then the path is kept
    ///     unchecked.
    package init(
        store: ConnectionsStore,
        state: ConnectionsPageState,
        machineKeys: @escaping () -> (any MachineKeyChecking)?
    ) {
        self.store = store
        self.state = state
        self.machineKeys = machineKeys
    }

    // MARK: - Add connection, Change key

    /// Adds what the form holds, in `folder` when one is given; the folder opens to show it.
    ///
    /// - Parameters:
    ///   - input: What the form holds.
    ///   - folder: The folder it goes to, `nil` for the top level.
    ///   - isWanted: Whether the dialog is still up: Cancel closes it at once, also while its action waits for
    ///     Keychain, and then the store takes back what it wrote.
    /// - Returns: What the notice tells, `nil` when nothing was added.
    /// - Throws: Why it could not be added, which the dialog shows.
    package func add(
        _ input: ConnectionFormInput,
        in folder: String?,
        while isWanted: () -> Bool
    ) async throws(AutomationActionError) -> Note? {
        // `connection` under its full name in the folder, of the environment chosen.
        func filed(_ connection: Connection) -> Connection {
            var connection = connection
            connection.name = ConnectionName.full(connection.name, in: folder)
            connection.environment = input.environment
            return connection
        }
        if let folder { state.collapsedFolders.remove(folder) }
        switch input.mode {
        case .mcp:
            let added = input.servers.map(filed).map { server in
                ConnectionsStore.Addition(
                    server,
                    values: Dictionary(
                        server.secretNames.map { ($0, input.secretValues[$0] ?? "") },
                        uniquingKeysWith: { first, _ in first }
                    )
                )
            }
            guard let first = added.first?.connection, try await store.add(added, while: isWanted) else { return nil }
            state.select(first.name)
            let title = added.count > 1 ? "Added \(added.count)" : "\(first.name) added"
            return Note(title: title, detail: Self.noticeOfTools)
        case .secret:
            let made = try Self.checked { () throws(ConnectionConfigError) in try Connection.secret(name: input.name) }
            let secret = filed(made)
            // The value goes by the name the scripts see it under, the folder left out.
            let addition = ConnectionsStore.Addition(secret, values: [made.name: input.value])
            guard try await store.add([addition], while: isWanted) else { return nil }
            state.select(secret.name)
            return Note(title: "\(secret.name) added", detail: "Pick it for a script in an automation.")
        case .ssh:
            let key = input.key ?? .pasted
            let server = filed(
                try Self.checked { () throws(ConnectionConfigError) in
                    try Connection.ssh(
                        name: input.name,
                        host: input.host,
                        port: input.port,
                        user: input.user,
                        key: Self.serverKey(key)
                    )
                }
            )
            let addition = ConnectionsStore.Addition.ssh(
                server,
                key: key == .pasted ? input.keyText : nil,
                passphrase: input.passphrase
            )
            guard try await store.add([addition], while: isWanted) else { return nil }
            state.select(server.name)
            // A host nobody trusted yet asks for its key now, while the user is here, not on an automation's first call.
            store.test(server.name)
            return Note(title: "\(server.name) added", detail: Self.noticeOfTools)
        }
    }

    /// Change key: keeps the key the form holds for the SSH connection `connection`.
    ///
    /// - Parameters:
    ///   - connection: The connection's full name.
    ///   - server: Its server as the dialog opened on it.
    ///   - shown: The connection as the dialog opened on it.
    ///   - input: What the form holds.
    ///   - isWanted: Whether the dialog is still up; Cancel takes back what was written.
    /// - Throws: Why the key could not be kept, which the dialog shows.
    package func changeKey(
        of connection: String,
        server: SSHServer,
        shown: Connection?,
        _ input: ConnectionFormInput,
        while isWanted: () -> Bool
    ) async throws(AutomationActionError) {
        let key = input.key ?? .pasted
        var changed = server
        changed.key = Self.serverKey(key)
        let saved = Connection(name: connection, kind: .ssh(changed), environment: shown?.environment)
        _ = try await store.changeKey(
            key == .pasted ? input.keyText : nil,
            passphrase: input.passphrase,
            of: saved,
            replacing: shown,
            while: isWanted
        )
    }

    /// Trusts the key a test of the form showed for a host.
    ///
    /// - Returns: Why it could not, `nil` once trusted.
    package func trust(_ key: SSHHostKey, of server: SSHServer) -> String? {
        do throws(AutomationActionError) {
            try store.trust(key, of: server)
            return nil
        } catch {
            return ErrorText.of(error)
        }
    }

    private static func serverKey(_ choice: ConnectionKeyChoice) -> SSHServer.Key {
        switch choice {
        case .file(let path): .file(path)
        case .pasted: .stored
        }
    }

    private static func checked(
        _ make: () throws(ConnectionConfigError) -> Connection
    ) throws(AutomationActionError) -> Connection {
        do throws(ConnectionConfigError) {
            return try make()
        } catch {
            throw .refused(reason: ErrorText.of(error))
        }
    }

    // MARK: - Key on <machine>

    /// Save of Key on <machine>: the server checks the file at `path` there, then it is kept as the connection's key
    /// on that server; an empty path takes it away.
    ///
    /// - Parameters:
    ///   - path: The path typed, trimmed.
    ///   - connection: The connection's full name.
    ///   - machine: The server's name.
    ///   - host: The server's host id.
    ///   - isWanted: Whether the dialog is still up: closed while the server checks, it keeps nothing.
    /// - Returns: What came of it.
    package func saveMachineKey(
        _ path: String,
        of connection: String,
        on machine: String,
        host: String,
        while isWanted: () -> Bool
    ) async -> DialogStep {
        if !path.isEmpty, let refused = await machineKeys()?.checkKey(at: path, on: machine) {
            return .failed(refused)
        }
        // Re-check after await: Cancel may have closed the dialog meanwhile, and then nothing is kept.
        guard isWanted() else { return .dropped }
        do throws(AutomationActionError) {
            try await store.setMachineKey(path.isEmpty ? nil : path, on: host, of: connection)
            return .done
        } catch {
            return .failed(ErrorText.of(error))
        }
    }

    // MARK: - Set secret, the host's key, Import

    /// Set secret or Change secret: keeps `value` of `secret` of `connection`; why it failed shows in its panel.
    package func setValue(_ value: String, of secret: String, in connection: String) async {
        do throws(AutomationActionError) {
            try await store.setValue(value, for: secret, in: connection)
            state.noteValue(secret, of: connection)
            state.changeProblems[connection] = nil
        } catch {
            state.changeProblems[connection] = ErrorText.of(error)
        }
    }

    /// Trust of the question about the host of `connection`; why it failed shows in its panel.
    package func trustHost(of connection: String) {
        do throws(AutomationActionError) {
            try store.trustHost(of: connection)
        } catch {
            state.changeProblems[connection] = ErrorText.of(error)
        }
    }

    /// Import of the connections picked; why one failed shows in its panel, and the first added is selected.
    ///
    /// - Returns: What the notice tells.
    package func importConnections(_ picked: [ImportedConnection]) async -> Note {
        var added: [String] = []
        for connection in picked {
            do throws(AutomationActionError) {
                try await store.add(connection)
                added.append(connection.connection.name)
            } catch {
                Self.log.error("Import failed", detail: error.description)
                state.changeProblems[connection.connection.name] = ErrorText.of(error)
            }
        }
        if let first = added.first { state.select(first) }
        return Note(title: "Imported \(added.count)", detail: Self.noticeOfTools)
    }
}

/// What came of the action of a dialog.
package enum DialogStep: Sendable, Hashable {
    /// Done: the dialog goes.
    case done
    /// Refused, with why: the dialog stays, and its action can be pressed again.
    case failed(String)
    /// Nothing done, as the dialog went meanwhile.
    case dropped
}

/// The action of a dialog that waits for its work: pressed again meanwhile, it does nothing; a refusal lets it be
/// pressed again.
package final class DialogSubmit {
    /// True from the press until a refusal; it stays once the work is done, as the dialog goes.
    package private(set) var isRunning = false

    package init() {}

    /// Runs `work` unless an earlier press still runs.
    ///
    /// - Returns: What came of it, `nil` when an earlier press still runs.
    package func run(_ work: () async -> DialogStep) async -> DialogStep? {
        guard !isRunning else { return nil }
        isRunning = true
        let step = await work()
        if case .failed = step { isRunning = false }
        return step
    }

    /// Runs `work` unless an earlier press still runs; what it throws refuses it.
    ///
    /// - Returns: What came of it, `nil` when an earlier press still runs.
    package func run(failing work: () async throws(AutomationActionError) -> Void) async -> DialogStep? {
        await run { () async -> DialogStep in
            do throws(AutomationActionError) {
                try await work()
                return .done
            } catch {
                return .failed(ErrorText.of(error))
            }
        }
    }
}
