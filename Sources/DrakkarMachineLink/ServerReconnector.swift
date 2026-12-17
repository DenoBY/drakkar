import DrakkarModel
import DrakkarRemote
import DrakkarState
import Foundation

/// The sign-in of a server of the list whose ssh asks a question, as Reconnect, Continue setup… and Sign in again…
/// run it: Connect a server with only Connect over ssh comes up at ssh's first question, and goes once signed in.
///
/// Without a jump host the password is asked once: Drakkar gives it to each password question of this sign-in that
/// follows another question, as a code that was wrong brings the password back, and forgets it with the card. Through a
/// jump host Drakkar cannot tell whose question it is, so it shows each as ssh asks it and fills nothing in.
///
/// It holds the card's model, which holds it weakly: whoever asked for the sign-in holds it.
@MainActor
final class ServerReconnector: ServerConnecting {
    /// The card it tells what happens, once a question brought it up.
    private(set) var model: ConnectServerModel?
    /// Shows a failure of ``signInAndCheck(_:)`` in the caller's own card while no question brought this one up, and
    /// waits for Try again (true) or Close (false); without it, the card comes up with the failure.
    private let onFailure: ((String) async -> Bool)?
    private let target: ConnectTarget
    private let session: any ServerSession
    /// Shows the card over the window the user works in.
    private let show: (MachineCardForm) -> any MachineCardShown
    private var card: (any MachineCardShown)?
    private var route = SSHRoute.direct
    /// The jump host the card names.
    private var jump: String? {
        if case .jump(let host) = route { host } else { nil }
    }
    private var pending: CheckedContinuation<AskpassAnswer, Never>?
    /// Try again (true) or Cancel (false) of a sign-in that failed after the card came up.
    private var retry: CheckedContinuation<Bool, Never>?
    /// The password typed, given to the password questions of this sign-in that come after another question.
    private var password: String?
    /// Whether the last question answered was a password: one asked right after means it was not taken.
    private var answeredPassword = false
    /// The question waiting for its answer, by kind.
    private var asked: AskpassPrompt?
    private var cancelled = false

    /// - Parameters:
    ///   - target: The server.
    ///   - session: Its ssh.
    ///   - show: Shows the card over the window the user works in.
    ///   - onFailure: Shows a failure of ``signInAndCheck(_:)`` in the caller's own card while no question brought this
    ///     one up, and waits for Try again (true) or Close (false); `nil` brings the card up with the failure.
    init(
        target: ConnectTarget,
        session: any ServerSession,
        show: @escaping (MachineCardForm) -> any MachineCardShown,
        onFailure: ((String) async -> Bool)?
    ) {
        self.target = target
        self.session = session
        self.show = show
        self.onFailure = onFailure
    }

    /// Signs in to the server, asking the user what ssh asks; a failure after the card came up offers Try again.
    ///
    /// - Returns: Whether it is signed in; false when the user cancelled or ssh failed with no card up.
    func signIn() async -> Bool {
        do throws(SSHFailure) {
            route = try await session.route()
        } catch {
            // Not knowing whose questions they are, it fills nothing in.
            route = .proxyCommand
        }
        defer { close() }
        while !cancelled {
            do throws(SSHFailure) {
                try await session.ensureSignedIn()
                return true
            } catch {
                guard error != .cancelled, !cancelled, let model else { return false }
                model.unreachable(ErrorText.of(error))
                let again = await withCheckedContinuation { retry = $0 }
                guard again else { return false }
                model.reached(.ssh)
            }
        }
        return false
    }

    /// Signs in to the server and looks at it, as Continue setup… asks.
    ///
    /// A failure of either shows with its reason and Try again, in the card or by ``onFailure``, so the setup never
    /// fails to open without a word. A failure that comes of the connection being closed or slow under the call is
    /// tried again once first.
    ///
    /// - Parameter check: Looks at the server over the signed-in ssh.
    /// - Returns: What the server has and lacks; `nil` when the user cancelled.
    func signInAndCheck(_ check: () async throws(HostInstallFailure) -> ServerCheck) async -> ServerCheck? {
        do throws(SSHFailure) {
            route = try await session.route()
        } catch {
            route = .proxyCommand
        }
        defer { close() }
        var retriedQuietly = false
        while !cancelled {
            let reason: String
            do throws(SSHFailure) {
                try await session.ensureSignedIn()
                model?.reached(.check)
                do throws(HostInstallFailure) {
                    return try await check()
                } catch .ssh(let failure) where Self.passes(failure) && !retriedQuietly {
                    retriedQuietly = true
                    continue
                } catch {
                    reason = ErrorText.of(error)
                }
            } catch  where Self.passes(error) && !retriedQuietly && !cancelled {
                retriedQuietly = true
                continue
            } catch {
                guard !cancelled else { return nil }
                reason = ErrorText.of(error)
            }
            guard !cancelled, await tryAgain(after: reason) else { return nil }
        }
        return nil
    }

    /// Shows `reason` with Try again, by ``onFailure`` or in the card, and waits for the user.
    ///
    /// - Returns: Whether to try again: false for Close or Cancel.
    private func tryAgain(after reason: String) async -> Bool {
        if model == nil, let onFailure { return await onFailure(reason) && !cancelled }
        let model = model ?? bringUp()
        model.unreachable(reason)
        let again = await withCheckedContinuation { retry = $0 }
        if again { model.reached(.ssh) }
        return again
    }

    /// Whether `failure` may pass by itself: the connection was closed under the call, or answered too slowly.
    private static func passes(_ failure: SSHFailure) -> Bool {
        failure == .cancelled || failure == .timedOut
    }

    /// Answers a question of ssh: the card shows it, or the password typed goes again.
    func ask(_ prompt: AskpassPrompt) async -> AskpassAnswer {
        guard !cancelled else { return .cancel }
        if prompt.kind == .notice { return .text("") }
        let isPassword =
            prompt.kind == .password || (prompt.kind == .verificationCode && prompt.text.contains("assword"))
        var refusal: String?
        if isPassword, route == .direct {
            if answeredPassword {
                // The same question right after its answer: ssh did not take it.
                password = nil
                refusal = "Permission denied: \(target.address) did not take the password."
            } else if let password {
                answeredPassword = true
                return .text(password)
            }
        }
        let model = model ?? bringUp()
        answerPending(.cancel)
        asked = prompt
        switch prompt.kind {
        case .hostKey:
            let (type, fingerprint) = ServerConnector.hostKey(in: prompt.text)
            model.asksHostKey(type: type, fingerprint: fingerprint)
        default:
            model.asks(prompt.text, note: note(isPassword: isPassword), refusal: refusal)
        }
        return await withCheckedContinuation { pending = $0 }
    }

    private func note(isPassword: Bool) -> String {
        if let jump {
            return
                "\(target.name) is reached through \(jump), so Drakkar shows each question of ssh as ssh asks it and "
                + "fills nothing in itself."
        }
        guard isPassword, route == .direct else { return ConnectServerModel.passOnce }
        return "Asked once: Drakkar gives it to ssh whenever this connection asks for it, then forgets it."
    }

    private func bringUp() -> ConnectServerModel {
        let model = ConnectServerModel(reconnecting: target, jump: jump, connector: self)
        model.onClose = { [weak self] in self?.close() }
        self.model = model
        card = show(.connectServer(model))
        return model
    }

    private func close() {
        card?.close()
        card = nil
        password = nil
        answerPending(.cancel)
        retry?.resume(returning: false)
        retry = nil
    }

    // MARK: - ServerConnecting

    /// Try again of a sign-in that failed.
    func connect(to target: ConnectTarget) {
        retry?.resume(returning: true)
        retry = nil
    }

    func trustHostKey() {
        answerPending(.text("yes"))
    }

    func answer(_ secret: String) {
        let isPassword =
            asked.map { $0.kind == .password || ($0.kind == .verificationCode && $0.text.contains("assword")) } ?? false
        if isPassword, route == .direct { password = secret }
        answeredPassword = isPassword
        answerPending(.text(secret))
    }

    // Adding a key and another key file belong to a new server's card.
    func addKey(password: String) {}
    func useAnotherKey() {}
    func checkPublicKey() {}

    func cancel() {
        cancelled = true
        close()
    }

    private func answerPending(_ answer: AskpassAnswer) {
        asked = nil
        pending?.resume(returning: answer)
        pending = nil
    }
}
