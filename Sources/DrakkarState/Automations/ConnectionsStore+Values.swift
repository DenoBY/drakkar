import DrakkarModel
import DrakkarProtocol

extension ConnectionsStore {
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

    static func sshValues(key: String?, passphrase: String) -> [String: String] {
        var values: [String: String] = [:]
        if let key { values[SSHServer.keySecretName] = key }
        if !passphrase.isEmpty { values[SSHServer.passphraseSecretName] = passphrase }
        return values
    }

    /// Adds new connections with the values the user typed, as one step: Keychain keeps them only with the settings.
    ///
    /// `isWanted` is asked before anything is written and again once Keychain answered, which may take a dialog: a
    /// form closed meanwhile takes every value back, as does a save that fails, and Keychain holds what it held. Those
    /// a sign-in may serve are tested at once (``ConnectionTester/testIfSignInServes(_:)``).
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
        additions.map(\.connection.name).forEach(testing.testIfSignInServes)
        return true
    }

    /// Saves what `staging` wrote the values of, unless the user gave up meanwhile: then the engine takes them back.
    ///
    /// - Returns: Whether it was saved.
    func commit(_ staging: ConnectionStaging, while isWanted: () -> Bool) async throws(AutomationActionError)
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
        testing.forget(connection.name)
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
}
