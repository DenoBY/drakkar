import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// A host of `~/.ssh/config` that Connect a server offers.
package struct SSHHostChoice: Identifiable, Hashable, Sendable {
    /// The `Host` name, such as `dev-4`.
    package var name: String
    /// `user@host` it resolves to.
    package var address: String
    /// The port it resolves to: the config's.
    package var port: Int
    /// The jump host, when it goes through one.
    package var jump: String?
    /// Whether it is a machine of Drakkar already.
    package var isAdded: Bool

    package var id: String { name }

    package init(name: String, address: String, port: Int = 22, jump: String? = nil, isAdded: Bool = false) {
        self.name = name
        self.address = address
        self.port = port
        self.jump = jump
        self.isAdded = isAdded
    }
}

/// The server Connect a server reaches: a host of `~/.ssh/config`, or `user@host` typed.
package struct ConnectTarget: Hashable, Sendable {
    /// The name the machine gets, such as `dev-4`.
    package var name: String
    /// `user@host`.
    package var address: String
    package var port: Int
    /// The `Host` of `~/.ssh/config` it is, whose settings ssh then takes; `nil` for `user@host` typed.
    package var configHost: String?

    package init(name: String, address: String, port: Int = 22, configHost: String? = nil) {
        self.name = name
        self.address = address
        self.port = port
        self.configHost = configHost
    }

    /// The host part of the address.
    package var host: String {
        address.split(separator: "@", maxSplits: 1).last.map(String.init) ?? address
    }
}

/// What connects to a server for Connect a server: ssh with its questions, then the first look at the server.
///
/// It answers through ``ConnectServerModel``'s events: ``ConnectServerModel/reached(_:)``,
/// ``ConnectServerModel/asksHostKey(type:fingerprint:)`` and the others.
@MainActor
package protocol ServerConnecting: AnyObject {
    /// Starts ssh to `target`; its questions and failures come back as events.
    func connect(to target: ConnectTarget)
    /// Trusts the server's host key, which ssh then adds to `~/.ssh/known_hosts`.
    func trustHostKey()
    /// Hands ssh the answer to its question once; nothing keeps it.
    func answer(_ secret: String)
    /// Puts this Mac's public key on the server with its password, as `ssh-copy-id` does.
    func addKey(password: String)
    /// Lets the user pick a key file Drakkar keeps for this machine.
    func useAnotherKey()
    /// Reads this Mac's public key again after the user made one: Retry of a missing key.
    func checkPublicKey()
    /// Stops what runs: Esc and Cancel.
    func cancel()
}

/// The steps of connecting, ticked as they pass.
package enum ConnectStep: Int, CaseIterable, Sendable {
    case ssh, check, setUp

    package var title: String {
        switch self {
        case .ssh: "Connect over ssh"
        case .check: "Check the server"
        case .setUp: "Set it up"
        }
    }
}

/// Connect a server: a host from `~/.ssh/config` or `user@host`, then ssh's questions and what can go wrong.
@Observable
@MainActor
package final class ConnectServerModel {
    /// Where connecting is.
    package enum Stage: Hashable, Sendable {
        /// Picking the host.
        case pick
        /// Connecting: the step on its way.
        case connecting(ConnectStep)
        /// The first connection: the server's key is not in `known_hosts`.
        case hostKey(type: String, fingerprint: String)
        /// ssh asks for a password, a code or a key passphrase: its own words.
        case question(String)
        /// The server knows no key of this Mac.
        case noKey(KeyStage)
        /// ssh got no answer; its own words.
        case unreachable(String)
        /// Not a Linux server; what it runs, such as `macOS (Darwin arm64)`.
        case notLinux(String)
    }

    /// Where adding this Mac's key is.
    package enum KeyStage: Hashable, Sendable {
        /// Offered, the commands to do it by hand shown or not.
        case offered(showsCommands: Bool)
        /// Asking the server's password once.
        case password
        case added
        /// This Mac has no public key to add: the user makes one with `ssh-keygen`.
        case missing
    }

    package var query = ""
    package var port = "22"
    /// The name typed for the server; `nil` until the user types one, as the field then shows ``suggestedName``.
    package var typedName: String?
    package private(set) var hosts: [SSHHostChoice]
    /// The host the arrows moved to.
    package var highlighted: String?
    package private(set) var stage: Stage = .pick
    /// The server connecting or connected to.
    package private(set) var target: ConnectTarget?
    /// The answer typed to ssh's question or the password asked for the key: sent once, then cleared.
    package var secret = ""
    /// Why the key was not added with the password typed, in ssh's words; `nil` while none failed.
    package private(set) var keyFailure: String?
    /// This Mac's public key, which Add this Mac's key puts on the server.
    package var publicKey: String
    /// A server of the list whose ssh asks a question: the card only signs in, through the jump host when there is one.
    package private(set) var reconnecting: Reconnecting?
    /// The sentence under ssh's question: what Drakkar does with the answer.
    package private(set) var questionNote = ConnectServerModel.passOnce
    /// The red line over ssh's question asked again: the answer before was not taken.
    package private(set) var questionRefusal: String?
    /// The `~/.ssh/config` file, as the list's heading shows it.
    package let configPath: String
    /// Runs once the server is connected and checked: the setup takes over.
    @ObservationIgnored private let onConnected: (ConnectTarget) -> Void
    /// Runs when the card should close.
    @ObservationIgnored private let onClose: () -> Void
    /// The names of the machines in the list, this Mac's among them: the new server takes none of them.
    package let machineNames: [String]
    /// Held by whoever shows the card, so a closed card does not keep the connection.
    @ObservationIgnored private weak var connector: (any ServerConnecting)?

    /// - Parameters:
    ///   - hosts: The hosts of the user's ssh config.
    ///   - connector: Signs in and hands over the answers.
    ///   - publicKey: This Mac's public key.
    ///   - configPath: The `~/.ssh/config` file, as the list's heading shows it.
    ///   - machineNames: The names of the machines in the list, which the new server takes none of.
    ///   - connected: Runs once the server is connected and checked: the setup takes over.
    ///   - closed: Runs when the card should close.
    package init(
        hosts: [SSHHostChoice],
        connector: any ServerConnecting,
        publicKey: String = "~/.ssh/id_ed25519.pub",
        configPath: String = "~/.ssh/config",
        machineNames: [String] = [],
        connected: @escaping (ConnectTarget) -> Void,
        closed: @escaping () -> Void
    ) {
        self.hosts = hosts
        self.connector = connector
        onConnected = connected
        onClose = closed
        self.publicKey = publicKey
        self.configPath = configPath
        self.machineNames = machineNames
        highlighted = hosts.first { !$0.isAdded }?.name
    }

    /// A server of the list being signed in to again, as its Reconnect, Continue setup… and Sign in again… do: the card
    /// has only Connect over ssh, and shows ssh's questions.
    package struct Reconnecting: Hashable, Sendable {
        /// The jump host ssh goes through, `nil` for none.
        package var jump: String?

        package init(jump: String?) {
            self.jump = jump
        }
    }

    /// The card of a saved server `target` whose ssh asks a question, with only Connect over ssh.
    ///
    /// - Parameters:
    ///   - target: The server.
    ///   - jump: The jump host of `ssh -G`, `nil` for none.
    ///   - connector: Signs in and hands over the answers.
    ///   - closed: Runs when the card should close.
    package init(
        reconnecting target: ConnectTarget,
        jump: String?,
        connector: any ServerConnecting,
        closed: @escaping () -> Void
    ) {
        hosts = []
        self.connector = connector
        onConnected = { _ in }
        onClose = closed
        publicKey = ""
        configPath = ""
        machineNames = []
        self.target = target
        reconnecting = Reconnecting(jump: jump)
        stage = .connecting(.ssh)
    }

    /// What a question's note says when Drakkar passes the answer on once.
    package static let passOnce = "ssh asks for it. Drakkar passes it to ssh once and doesn't keep it."

    /// The steps the card shows: only Connect over ssh for a server of the list.
    package var shownSteps: [ConnectStep] {
        reconnecting == nil ? ConnectStep.allCases : [.ssh]
    }

    /// The detail of Connect over ssh: the address and port, or the jump host it goes through.
    package var sshDetail: String? {
        if let jump = reconnecting?.jump { return "ProxyJump \(jump)" }
        return target.map { "\($0.address):\($0.port)" }
    }

    /// The title's muted part: the machine and its address, and the jump host.
    package var subtitle: String? {
        guard stage != .pick, let target else { return nil }
        let via = reconnecting?.jump.map { " via \($0)" } ?? ""
        return "\(target.name) · \(target.address)\(via)"
    }

    // MARK: - Picking

    /// The hosts whose name or address has the query, in the file's order.
    package var matches: [SSHHostChoice] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return hosts }
        return hosts.filter { $0.name.lowercased().contains(query) || $0.address.lowercased().contains(query) }
    }

    /// The first host of the matches that is added already, for the note under the list.
    package var addedMatch: SSHHostChoice? { matches.first(where: \.isAdded) }

    /// The query changed: the highlight goes to the first host it matches that is not added yet.
    package func queryChanged() {
        if let highlighted, matches.contains(where: { $0.name == highlighted && !$0.isAdded }) { return }
        highlighted = matches.first { !$0.isAdded }?.name
    }

    /// Moves the highlight by `offset` over the hosts not added yet.
    package func move(by offset: Int) {
        let choices = matches.filter { !$0.isAdded }
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex { $0.name == highlighted } ?? (offset > 0 ? -1 : choices.count)
        highlighted = choices[min(max(index + offset, 0), choices.count - 1)].name
    }

    /// The server Connect would reach: the highlighted host on its config's port, else `user@host` typed on the port
    /// typed.
    package var pickedTarget: ConnectTarget? {
        if let host = matches.first(where: { $0.name == highlighted && !$0.isAdded }) {
            return ConnectTarget(name: host.name, address: host.address, port: host.port, configHost: host.name)
        }
        let port = Int(port.trimmingCharacters(in: .whitespaces)) ?? 0
        guard (1...65_535).contains(port) else { return nil }
        let typed = query.trimmingCharacters(in: .whitespaces)
        guard Self.isAddress(typed) else { return nil }
        let host = typed.split(separator: "@", maxSplits: 1).last.map(String.init) ?? typed
        return ConnectTarget(name: Self.name(ofHost: host), address: typed, port: port)
    }

    /// The name a typed host gets: its first label, `box` of `box.example.org`; an IP address whole, as its first
    /// number would name nothing.
    static func name(ofHost host: String) -> String {
        let isIP = host.contains(":") || host.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
        if isIP { return host }
        return host.split(separator: ".").first.map(String.init) ?? host
    }

    /// Whether `text` reads as `user@host`: one `@` between a user and a host, no spaces.
    package static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty && !text.contains(" ")
    }

    // MARK: - The name

    /// The name the server gets unless the user types another: the `Host` of `~/.ssh/config` picked, else the typed
    /// host's first label or its IP address; `box-2` while a machine is named `box`.
    package var suggestedName: String {
        guard let name = pickedTarget?.name else { return "" }
        let taken = Set(machineNames.map { $0.lowercased() })
        return NumberedName.free(name) { taken.contains($0.lowercased()) }
    }

    /// The name the server gets: the one typed, the suggested one while the field is empty.
    package var name: String {
        let typed = ServerName.trimmed(typedName ?? "")
        return typed.isEmpty ? suggestedName : typed
    }

    /// The Name field: the suggested name until the user types.
    package var nameField: String {
        get { typedName ?? suggestedName }
        set { typedName = newValue }
    }

    /// Why the server can't take ``name``, as the line under the field says it; `nil` while it can or no server is
    /// picked yet.
    package var nameProblem: String? {
        guard pickedTarget != nil else { return nil }
        return ServerName.problem(name, others: machineNames)
    }

    /// Picks `host` and connects.
    package func pick(_ host: SSHHostChoice) {
        guard !host.isAdded else { return }
        highlighted = host.name
        confirm()
    }

    // MARK: - The action and the hint

    /// The default action's button title.
    package var actionTitle: String {
        switch stage {
        case .pick, .connecting, .notLinux: "Connect"
        case .hostKey: "Trust and connect"
        case .question: "Send"
        case .unreachable: "Try again"
        case .noKey(.offered): "Add this Mac's key…"
        case .noKey(.password): "Add key"
        case .noKey(.added): "Connect"
        case .noKey(.missing): "Retry"
        }
    }

    /// Whether the default action can run now.
    package var canConfirm: Bool {
        switch stage {
        case .pick: pickedTarget != nil && nameProblem == nil
        case .connecting, .notLinux: false
        case .question, .noKey(.password): !secret.isEmpty
        case .hostKey, .unreachable, .noKey: true
        }
    }

    /// The key hint of the footer.
    package var hints: [KeyHint] {
        switch stage {
        case .pick: [KeyHint("↑↓", "pick"), KeyHint("↵", "connect"), KeyHint("Esc", "cancel")]
        case .connecting, .noKey(.added): [KeyHint("Esc", "cancel")]
        case .hostKey: [KeyHint("↵", "trust"), KeyHint("Esc", "cancel")]
        case .question: [KeyHint("↵", "send"), KeyHint("Esc", "cancel")]
        case .unreachable: [KeyHint("↵", "try again"), KeyHint("Esc", "cancel")]
        case .noKey(.missing): [KeyHint("↵", "retry"), KeyHint("Esc", "cancel")]
        case .noKey: [KeyHint("↵", "add key"), KeyHint("Esc", "cancel")]
        case .notLinux: [KeyHint("Esc", "close")]
        }
    }

    /// Runs the default action of the stage: ↵ and the button.
    package func confirm() {
        guard canConfirm, let connector else { return }
        switch stage {
        case .pick:
            guard var target = pickedTarget else { return }
            target.name = name
            self.target = target
            stage = .connecting(.ssh)
            connector.connect(to: target)
        case .hostKey:
            stage = .connecting(.ssh)
            connector.trustHostKey()
        case .question:
            let answer = secret
            secret = ""
            stage = .connecting(.ssh)
            connector.answer(answer)
        case .unreachable:
            guard let target else { return }
            stage = .connecting(.ssh)
            connector.connect(to: target)
        case .noKey(let key):
            confirm(key, connector)
        case .connecting, .notLinux:
            break
        }
    }

    /// The default action while this Mac's key is missing on the server.
    private func confirm(_ key: KeyStage, _ connector: any ServerConnecting) {
        switch key {
        case .offered:
            stage = .noKey(.password)
        case .password:
            let password = secret
            secret = ""
            keyFailure = nil
            connector.addKey(password: password)
        case .missing:
            connector.checkPublicKey()
        case .added:
            guard let target else { return }
            stage = .connecting(.ssh)
            connector.connect(to: target)
        }
    }

    /// Esc and Cancel: stops what runs and closes.
    package func cancel() {
        if case .pick = stage {} else { connector?.cancel() }
        onClose()
    }

    /// Show commands and Hide commands under the missing key.
    package func toggleCommands() {
        guard case .noKey(.offered(let shows)) = stage else { return }
        stage = .noKey(.offered(showsCommands: !shows))
    }

    /// Use another key file….
    package func useAnotherKey() {
        connector?.useAnotherKey()
    }

    /// The command that puts this Mac's key on the server by hand.
    package var copyIDCommand: String {
        "ssh-copy-id -i \(publicKey) \(target?.address ?? "user@host")"
    }

    /// The `Host` block that points ssh at another key.
    package var configBlock: String {
        let target = target ?? ConnectTarget(name: "server", address: "user@host")
        let user = target.address.contains("@") ? target.address.split(separator: "@").first.map(String.init) : nil
        // A name may have spaces, which neither a `Host` nor a file's name takes.
        let alias = target.name.replacing(" ", with: "-")
        return [
            "Host \(alias)",
            "  HostName \(target.host)",
            user.map { "  User \($0)" },
            "  IdentityFile ~/.ssh/\(alias)_ed25519",
        ]
        .compactMap(\.self).joined(separator: "\n")
    }

    // MARK: - What the connection tells

    /// A step of connecting passed: the next one runs.
    package func reached(_ step: ConnectStep) {
        stage = .connecting(step)
    }

    /// ssh met a host key it does not know.
    package func asksHostKey(type: String, fingerprint: String) {
        stage = .hostKey(type: type, fingerprint: fingerprint)
    }

    /// ssh asks a question: a password, a code, a passphrase.
    ///
    /// - Parameters:
    ///   - prompt: ssh's words.
    ///   - note: What Drakkar does with the answer.
    ///   - refusal: Why the same question comes again, `nil` for a first one.
    package func asks(_ prompt: String, note: String = ConnectServerModel.passOnce, refusal: String? = nil) {
        secret = ""
        questionNote = note
        questionRefusal = refusal
        stage = .question(prompt)
    }

    /// The server refused every key of this Mac.
    package func lacksKey() {
        stage = .noKey(.offered(showsCommands: false))
    }

    /// This Mac's key is on the server now.
    package func keyAdded() {
        keyFailure = nil
        stage = .noKey(.added)
    }

    /// The password typed did not add the key: it asks again, with ssh's reason.
    package func keyNotAdded(_ reason: String) {
        secret = ""
        keyFailure = reason
        stage = .noKey(.password)
    }

    /// The server knows no key of this Mac, and this Mac has none at ``publicKey`` to add.
    package func lacksPublicKey() {
        stage = .noKey(.missing)
    }

    /// The command that makes the key Add this Mac's key puts on the server.
    package var keygenCommand: String {
        "ssh-keygen -t ed25519 -f \(publicKey.hasSuffix(".pub") ? String(publicKey.dropLast(4)) : publicKey)"
    }

    /// ssh got no answer from the server.
    package func unreachable(_ output: String) {
        stage = .unreachable(output)
    }

    /// The server runs something other than Linux.
    package func notLinux(_ system: String) {
        stage = .notLinux(system)
    }

    /// Connected and checked: the setup takes over.
    package func connected() {
        guard let target else { return }
        stage = .connecting(.setUp)
        onConnected(target)
    }
}
