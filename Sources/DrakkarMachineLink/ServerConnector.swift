import DrakkarModel
import DrakkarRemote
import DrakkarUI
import Foundation

/// A server Connect a server reached and looked at: what its setup goes on with.
package struct ConnectedServer: Sendable {
    package var target: ConnectTarget
    package var session: any ServerSession
    package var check: ServerCheck
    /// The key file chosen for the server with Use another key file…, `nil` for ssh's own choice.
    package var keyFile: String?
    /// Takes the questions of its ssh once the list adds the server; `nil` when they go to the list already.
    var prompts: PromptRelay?

    package init(target: ConnectTarget, session: any ServerSession, check: ServerCheck, keyFile: String?) {
        self.target = target
        self.session = session
        self.check = check
        self.keyFile = keyFile
    }
}

/// Where the questions of the ssh Connect a server made go once its card is gone: the card's connector goes with
/// the card, while the ssh lives on as the server's.
final class PromptRelay {
    /// Answers the questions from now on; `nil` while the card asks them.
    var next: AskpassHandler?
}

/// Connect a server over the system ssh: signs in with the user's answers in the card, adds this Mac's key with a
/// password, and takes the first look at the server.
///
/// It holds the card's model weakly: whoever shows the card holds both.
package final class ServerConnector: ServerConnecting {
    /// The card it tells what happens.
    package weak var model: ConnectServerModel?
    /// The server reached and looked at, once the card says it is connected.
    package private(set) var connected: ConnectedServer?
    private let makeSession: ServerSessionMaker
    private let makeChecker: (any ServerSession) -> any ServerChecking
    private let publicKey: () throws -> String
    private let pickKeyFile: () async -> String?
    /// Runs when the user chose another key file for a server: the machine keeps it.
    private let onKeyFile: (ConnectTarget, String) -> Void
    private var session: Session?
    private var keyFile: String?
    private var work: Task<Void, Never>?
    /// The question of ssh waiting for the user's answer in the card.
    private var pending: CheckedContinuation<AskpassAnswer, Never>?
    /// The password Add this Mac's key gives ssh once.
    private var keyPassword: String?
    /// How the ssh of Add this Mac's key reaches the server while it runs: only a direct one gets the password, since
    /// through a jump host or a proxy command the question may be theirs.
    private var keyRoute: SSHRoute?
    /// Whether ssh asked for the password again while Add this Mac's key ran: the one typed was wrong.
    private var passwordRefused = false

    /// Creates the connector of one card.
    ///
    /// - Parameters:
    ///   - makeSession: Makes the ssh of a server.
    ///   - makeChecker: Makes the first look at a server over its ssh: the `HostInstaller` of the app's binaries.
    ///   - publicKey: Reads this Mac's public key, the line Add this Mac's key puts on the server.
    ///   - pickKeyFile: Asks the user for a key file; `nil` when they cancel.
    ///   - onKeyFile: Runs when the user chose another key file for a server: the machine keeps it.
    package init(
        makeSession: @escaping ServerSessionMaker,
        makeChecker: @escaping (any ServerSession) -> any ServerChecking,
        publicKey: @escaping () throws -> String,
        pickKeyFile: @escaping () async -> String? = { nil },
        onKeyFile: @escaping (ConnectTarget, String) -> Void = { _, _ in }
    ) {
        self.makeSession = makeSession
        self.makeChecker = makeChecker
        self.publicKey = publicKey
        self.pickKeyFile = pickKeyFile
        self.onKeyFile = onKeyFile
    }

    // MARK: - ServerConnecting

    package func connect(to target: ConnectTarget) {
        start { connector in await connector.run(target) }
    }

    package func trustHostKey() {
        answerPending(.text("yes"))
    }

    package func answer(_ secret: String) {
        answerPending(.text(secret))
    }

    package func addKey(password: String) {
        guard let target = model?.target else { return }
        start { connector in await connector.addKey(to: target, password: password) }
    }

    package func useAnotherKey() {
        guard let target = model?.target else { return }
        start { connector in
            guard let file = await connector.pickKeyFile() else { return }
            connector.keyFile = file
            connector.onKeyFile(target, file)
            await connector.dropSession()
            connector.model?.reached(.ssh)
            await connector.run(target)
        }
    }

    package func checkPublicKey() {
        if hasPublicKey { model?.lacksKey() } else { model?.lacksPublicKey() }
    }

    /// Stops what runs and closes the ssh of a server not connected yet, and waits for it: the app quits.
    package func close() async {
        work?.cancel()
        work = nil
        answerPending(.cancel)
        guard connected == nil else { return }
        await dropSession()
    }

    package func cancel() {
        work?.cancel()
        work = nil
        answerPending(.cancel)
        guard connected == nil else { return }
        Task { await dropSession() }
    }

    // MARK: - Connecting

    private func start(_ body: @escaping @MainActor (ServerConnector) async -> Void) {
        work?.cancel()
        answerPending(.cancel)
        work = Task { [weak self] in
            guard let self else { return }
            await body(self)
        }
    }

    private func run(_ target: ConnectTarget) async {
        let session: any ServerSession
        let prompts: PromptRelay
        do {
            (session, prompts) = try await self.session(for: target)
            try await session.ensureSignedIn()
        } catch let failure as SSHFailure {
            signInFailed(failure)
            return
        } catch {
            model?.unreachable(ErrorText.of(error))
            return
        }
        guard !Task.isCancelled else { return }
        model?.reached(.check)
        let check: ServerCheck
        do {
            check = try await makeChecker(session).check()
        } catch {
            guard !Task.isCancelled else { return }
            model?.unreachable(ErrorText.of(error))
            return
        }
        guard !Task.isCancelled else { return }
        if check.os != "Linux" {
            model?.notLinux(Self.system(of: check))
            return
        }
        var server = ConnectedServer(target: target, session: session, check: check, keyFile: keyFile)
        server.prompts = prompts
        connected = server
        model?.connected()
    }

    private func signInFailed(_ failure: SSHFailure) {
        guard !Task.isCancelled else { return }
        switch failure {
        case .cancelled: break
        case .authenticationFailed: if hasPublicKey { model?.lacksKey() } else { model?.lacksPublicKey() }
        default: model?.unreachable(ErrorText.of(failure))
        }
    }

    /// Whether this Mac has the public key Add this Mac's key puts on the server.
    private var hasPublicKey: Bool {
        (try? publicKey()).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    }

    /// Puts this Mac's key on the server after a sign-in with its password, as `ssh-copy-id` does.
    private func addKey(to target: ConnectTarget, password: String) async {
        let key: String
        do {
            key = try publicKey().trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            model?.unreachable("This Mac's public key does not read: \(ErrorText.of(error))")
            return
        }
        passwordRefused = false
        defer {
            keyPassword = nil
            keyRoute = nil
            passwordRefused = false
        }
        do {
            let session = try await self.session(for: target).session
            do throws(SSHFailure) {
                keyRoute = try await session.route()
            } catch {
                // Not knowing whose questions they are, it fills nothing in.
                keyRoute = .proxyCommand
            }
            guard !Task.isCancelled else { return }
            if keyRoute == .direct { keyPassword = password }
            try await session.ensureSignedIn()
            let run = try await session.run(Self.appendKey, input: Array((key + "\n").utf8), limit: .seconds(30))
            guard run.status == 0 else {
                model?.keyNotAdded(run.errors.isEmpty ? "The key was not added." : run.errors)
                return
            }
        } catch let failure as SSHFailure {
            guard !Task.isCancelled else { return }
            if passwordRefused || failure == .authenticationFailed {
                await dropSession()
                guard !Task.isCancelled else { return }
                model?.keyNotAdded("Permission denied: \(target.address) did not take the password.")
            } else {
                signInFailed(failure)
            }
            return
        } catch {
            model?.unreachable(ErrorText.of(error))
            return
        }
        model?.keyAdded()
    }

    /// Adds the key it reads on stdin to `~/.ssh/authorized_keys` unless it is there; the folder and the file only
    /// the user reads.
    package static let appendKey = RemoteCommand([
        "/bin/sh", "-c",
        RemoteCommand.oneLine(
            """
            umask 077
            mkdir -p "$HOME/.ssh" && touch "$HOME/.ssh/authorized_keys" || exit 1
            read -r k
            grep -qxF "$k" "$HOME/.ssh/authorized_keys" || echo "$k" >>"$HOME/.ssh/authorized_keys"
            """
        ),
    ])

    // MARK: - The session

    /// The ssh of the server picked, with where its questions go.
    private struct Session {
        var target: ConnectTarget
        var session: any ServerSession
        var prompts: PromptRelay
    }

    private func session(
        for target: ConnectTarget
    ) async throws(SSHTargetError) -> (session: any ServerSession, prompts: PromptRelay) {
        if let session, session.target == target { return (session.session, session.prompts) }
        await dropSession()
        let prompts = PromptRelay()
        let made = try makeSession(target, keyFile) { [weak self] prompt in
            if let next = await prompts.next { return await next(prompt) }
            return await self?.ask(prompt) ?? .cancel
        }
        session = Session(target: target, session: made, prompts: prompts)
        return (made, prompts)
    }

    private func dropSession() async {
        guard let old = session else { return }
        session = nil
        await old.session.close()
    }

    /// Shows ssh's question in the card and waits for the answer; the password of Add this Mac's key goes at once over
    /// a direct ssh.
    private func ask(_ prompt: AskpassPrompt) async -> AskpassAnswer {
        // Keyboard-interactive sign-in asks for the password as a question of the server's own words.
        let asksPassword =
            prompt.kind == .password || (prompt.kind == .verificationCode && prompt.text.contains("assword"))
        if asksPassword, let password = keyPassword {
            // Once: a second question means the password was wrong.
            keyPassword = nil
            return .text(password)
        }
        if asksPassword, keyRoute == .direct, work != nil, model?.stage == .noKey(.password) {
            passwordRefused = true
            return .cancel
        }
        switch prompt.kind {
        case .notice: return .text("")
        case .hostKey:
            let (type, fingerprint) = Self.hostKey(in: prompt.text)
            model?.asksHostKey(type: type, fingerprint: fingerprint)
        case .password, .passphrase, .verificationCode, .confirmation:
            model?.asks(prompt.text)
        }
        answerPending(.cancel)
        return await withCheckedContinuation { pending = $0 }
    }

    private func answerPending(_ answer: AskpassAnswer) {
        pending?.resume(returning: answer)
        pending = nil
    }

    /// The key's type and fingerprint in ssh's host key question: `ED25519 key fingerprint is SHA256:…`, or
    /// `… is: SHA256:…` as OpenSSH 9.8 and later print it.
    package static func hostKey(in text: String) -> (type: String, fingerprint: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let range = line.firstRange(of: " key fingerprint is") else { continue }
            let type = line[..<range.lowerBound].split(separator: " ").last.map(String.init) ?? ""
            let fingerprint = line[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ":. "))
            return (type, fingerprint)
        }
        return ("", text)
    }

    /// What a server that is not Linux runs, such as `macOS (Darwin arm64)`.
    package static func system(of check: ServerCheck) -> String {
        let system = "\(check.os) \(check.architecture)".trimmingCharacters(in: .whitespaces)
        return check.os == "Darwin" ? "macOS (\(system))" : system
    }
}
