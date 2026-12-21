import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// What Add connection holds and decides; Change key is the same form without its kinds.
@Observable
package final class ConnectionAddForm {
    package struct Texts: Sendable, Hashable {
        package var config = ""
        package var serverName = ""
        package var secretName = ""
        package var host = ""
        package var port = ""
        package var user = ""
        package var value = ""
        package var passphrase = ""
        package var keyText = ""
        /// The values typed for the servers' `${NAME}`, by name.
        package var secretValues: [String: String] = [:]

        package init() {}
    }

    package struct Problem: Sendable, Hashable {
        package var message: String
        package var fix: String
    }

    package private(set) var mode: ConnectionAddMode
    /// `nil` for Add connection.
    package let changesKeyOf: String?
    package private(set) var texts = Texts()
    package private(set) var keys: [SSHKeyFile] = []
    package private(set) var key: ConnectionKeyChoice?
    package private(set) var environment: ServerEnvironment?
    package private(set) var test: ConnectionsStore.DraftResult?

    private var saveProblem: Problem?
    private var testedServer: SSHServer?
    @ObservationIgnored private(set) var testing: Task<Void, Never>?
    @ObservationIgnored private var testRun = 0
    private let naming: () -> ConnectionNaming
    private let runTest: (ConnectionsStore.Draft) async -> ConnectionsStore.DraftResult
    private let runTrust: (SSHHostKey, SSHServer) -> String?

    /// - Parameters:
    ///   - draft: What it opens with.
    ///   - connection: The connection whose key Change key changes, `nil` for Add connection.
    ///   - naming: What a new connection's name is checked against.
    ///   - test: Tests what the form holds; nothing is saved.
    ///   - trust: Trusts the key a test showed for a host; returns why it could not.
    package init(
        draft: ConnectionAddDraft,
        changesKeyOf connection: String?,
        naming: @escaping () -> ConnectionNaming,
        test: @escaping (ConnectionsStore.Draft) async -> ConnectionsStore.DraftResult,
        trust: @escaping (SSHHostKey, SSHServer) -> String?
    ) {
        mode = draft.mode
        changesKeyOf = connection
        key = draft.key
        self.naming = naming
        runTest = test
        runTrust = trust
        texts.config = draft.text
        texts.serverName = draft.name
        texts.secretName = draft.name
        texts.host = draft.host
        texts.port = draft.port
        texts.user = draft.user
        texts.value = draft.value
        texts.keyText = draft.keyText
    }

    // MARK: - What it shows

    package var isChangingKey: Bool { changesKeyOf != nil }

    package var showsKeyFields: Bool { isChangingKey || mode == .ssh }

    package var showsPassphrase: Bool {
        guard showsKeyFields else { return false }
        switch key {
        case .pasted: return true
        case .file(let path): return needsPassphrase(path)
        case nil: return false
        }
    }

    package var showsEnvironment: Bool { !isChangingKey && mode != .secret }

    package var showsTestRow: Bool { !isChangingKey && mode != .secret }

    /// Whether only ⌘Return runs the action: Return makes a line in a multi-line field.
    package var isMultiLine: Bool {
        (mode == .mcp && !isChangingKey) || (showsKeyFields && key == .pasted)
    }

    package var buttonTitle: String {
        if isChangingKey { return "Save" }
        if mode == .mcp, case .servers(let servers, _) = reading, servers.count > 1 {
            return "Add \(servers.count)"
        }
        return "Add"
    }

    package var foundServers: [Connection] {
        guard isMCP, case .servers(let servers, _) = reading else { return [] }
        return servers
    }

    package var wantedSecrets: [String] {
        guard isMCP, case .servers(_, let secrets) = reading else { return [] }
        return secrets
    }

    package var problem: Problem? {
        if let saveProblem { return saveProblem }
        if isMCP, case .problem(let reason) = reading { return Problem(message: reason.message, fix: reason.fix) }
        if let reason = nameProblem, !isChangingKey { return Problem(message: reason.message, fix: reason.fix) }
        return nil
    }

    // MARK: - What it holds

    package var canConfirm: Bool {
        if isChangingKey { return isKeyReady }
        switch mode {
        case .mcp:
            guard case .servers(_, let secrets) = reading else { return false }
            return secrets.allSatisfy { texts.secretValues[$0]?.trimmed.isEmpty == false }
        case .ssh:
            return !texts.serverName.trimmed.isEmpty && !texts.host.trimmed.isEmpty
                && !texts.user.trimmed.isEmpty && Int(texts.port.trimmed) != nil
                && nameProblem == nil && isKeyReady
        case .secret:
            return !texts.secretName.trimmed.isEmpty && nameProblem == nil && !texts.value.trimmed.isEmpty
        }
    }

    package var input: ConnectionFormInput {
        let servers: [Connection]
        if case .servers(let read, _) = reading { servers = read } else { servers = [] }
        return ConnectionFormInput(
            mode: mode,
            servers: servers,
            secretValues: secretValues,
            name: mode == .secret ? texts.secretName.trimmed : texts.serverName.trimmed,
            host: texts.host.trimmed,
            port: Int(texts.port.trimmed) ?? 22,
            user: texts.user.trimmed,
            key: key,
            keyText: texts.keyText,
            passphrase: texts.passphrase,
            value: texts.value,
            environment: showsEnvironment ? environment : nil
        )
    }

    /// What the test tries, `nil` until Host, User and Key are there, or JSON that reads as servers.
    package var draft: ConnectionsStore.Draft? {
        switch mode {
        case .mcp:
            guard case .servers(let servers, _) = reading else { return nil }
            return .mcp(servers, values: secretValues)
        case .ssh:
            let host = texts.host.trimmed
            let user = texts.user.trimmed
            guard !host.isEmpty, !user.isEmpty, let port = Int(texts.port.trimmed), let key,
                key != .pasted || !texts.keyText.trimmed.isEmpty
            else { return nil }
            return .ssh(
                SSHServer(host: host, port: port, user: user, key: key.serverKey),
                pastedKey: key == .pasted ? texts.keyText : nil,
                passphrase: texts.passphrase
            )
        case .secret:
            return nil
        }
    }

    private var isMCP: Bool { mode == .mcp && !isChangingKey }

    private var reading: ConnectionForm.Reading {
        ConnectionForm.read(texts.config, naming: naming())
    }

    private var secretValues: [String: String] {
        Dictionary(wantedSecrets.map { ($0, texts.secretValues[$0] ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    private var nameProblem: ConnectionConfigError? {
        switch mode {
        case .ssh: ConnectionForm.serverNameProblem(texts.serverName, naming: naming())
        case .secret: ConnectionForm.secretNameProblem(texts.secretName, naming: naming())
        case .mcp: nil
        }
    }

    private var isKeyReady: Bool {
        switch key {
        case .pasted: !texts.keyText.trimmed.isEmpty
        case .file(let path): !needsPassphrase(path) || !texts.passphrase.isEmpty
        case nil: false
        }
    }

    private func needsPassphrase(_ path: String) -> Bool {
        keys.first { $0.path == path }?.isEncrypted == true
    }

    // MARK: - Changes

    /// Takes what the fields hold now.
    ///
    /// A change drops the reason of a failed save, and, unless only the SSH name changed, what a test found: the
    /// name is not what a test tries.
    package func type(_ typed: Texts) {
        guard typed != texts else { return }
        var renamed = texts
        renamed.serverName = typed.serverName
        texts = typed
        saveProblem = nil
        if renamed != typed { forgetTest() }
        dropValuesOfGoneSecrets()
    }

    package func pick(mode picked: ConnectionAddMode) {
        mode = picked
        saveProblem = nil
        forgetTest()
        dropValuesOfGoneSecrets()
    }

    package func pick(key choice: ConnectionKeyChoice) {
        key = choice
        saveProblem = nil
        forgetTest()
    }

    package func pick(environment picked: ServerEnvironment?) {
        environment = picked
    }

    /// Takes the keys found in `~/.ssh`; the first choice is `id_ed25519` when there is one.
    package func use(keys found: [SSHKeyFile]) {
        keys = found
        guard key == nil else { return }
        let preferred = found.first { $0.relativePath == "id_ed25519" } ?? found.first
        key = preferred.map { .file($0.path) } ?? .pasted
    }

    /// Shows why the save failed, until the next edit.
    package func show(saveProblem text: String) {
        saveProblem = Problem(message: text, fix: isChangingKey ? "The key stays as it was." : "Nothing was added.")
    }

    // A secret the JSON no longer asks for has no field: its value must not come back with it.
    private func dropValuesOfGoneSecrets() {
        let wanted = Set(wantedSecrets)
        let kept = texts.secretValues.filter { wanted.contains($0.key) }
        if kept != texts.secretValues { texts.secretValues = kept }
    }

    // MARK: - Test

    package var isTestReady: Bool { draft != nil }

    package var canTrust: Bool { test?.hostKey != nil && testedServer != nil }

    /// `Connected to deploy@example.com:22 · 0.4 s`, `Started · 14 tools`, `Needs sign-in — sign in after adding`.
    package var passedWords: String {
        guard case .passed(let pass)? = test?.state else { return "" }
        switch pass {
        case .connected(let seconds):
            let place = testedServer.map { "Connected to \($0.address(withPort: true))" } ?? "Connected"
            return "\(place) · \(ConnectionTestPass.seconds(seconds)) s"
        case .started, .needsSignIn:
            return pass.words
        }
    }

    /// Tests what the form holds; a change of what it tries while it runs drops what it finds.
    package func startTest() {
        guard let draft else { return }
        testing?.cancel()
        testRun += 1
        let run = testRun
        if case .ssh(let server, _, _) = draft { testedServer = server } else { testedServer = nil }
        test = ConnectionsStore.DraftResult(state: .running)
        testing = Task { [weak self, runTest] in
            let result = await runTest(draft)
            // Re-check after await: a newer test or an edit meanwhile owns the row now.
            guard let self, self.testRun == run else { return }
            self.test = result
        }
    }

    /// Trusts the host key the test stopped at and tests again; a key that can't be kept fails the test with why.
    package func trust() {
        guard let key = test?.hostKey, let server = testedServer else { return }
        if let refused = runTrust(key, server) {
            test = ConnectionsStore.DraftResult(
                state: .failed(ConnectionFailure(.other("Not trusted"), detail: refused))
            )
            return
        }
        startTest()
    }

    private func forgetTest() {
        testing?.cancel()
        testing = nil
        testRun += 1
        test = nil
    }
}

extension String {
    fileprivate var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
