import Darwin
import DrakkarModel
import DrakkarProtocol
import Foundation

/// The way to a machine that `RemoteHostClient` keeps open: a fresh transport on each connect.
package protocol RemoteLink: Sendable {
    /// Opens a transport to the machine's host.
    ///
    /// - Parameter interactive: Whether the user is waiting for this connect and may be asked for a
    ///   password, a code or a host key; an automatic reconnect is not.
    /// - Returns: The transport.
    /// - Throws: `SSHFailure` when the machine cannot be reached or signed in to; `.signInNeeded` when
    ///   a connect that is not interactive would have to ask.
    func open(interactive: Bool) async throws(SSHFailure) -> any HostTransport

    /// Tells why a transport from `open(interactive:)` ended, and leaves the link ready for the next `open()`.
    ///
    /// Not asked about a transport whose host refused the handshake: a channel this side closed counts as one that
    /// went unanswered.
    ///
    /// - Parameter transport: The transport that ended.
    /// - Returns: Why it ended; `nil` when the host just closed it.
    func ended(_ transport: any HostTransport) async -> SSHFailure?

    /// Checks the way to the machine after the Mac woke or the network changed.
    ///
    /// - Returns: Whether it still answers; `false` makes the client reconnect at once.
    func isHealthy() async -> Bool

    /// Closes the link: Drakkar's own master exits.
    func close() async
}

/// ssh to one machine: a ControlMaster that signs in once, and a channel over it for each connect.
///
/// - The master is the user's own when one is alive for the host (its `ControlPath` from
///   `~/.ssh/config`, a socket of this user in a folder others cannot write); Drakkar never stops it,
///   and passes it over once a channel through it timed out, until another process takes its place.
///   Otherwise Drakkar starts one in the foreground with its socket in the private folder and stops
///   it with the link. A watcher closes it when the app goes without stopping it, as in a crash; one left
///   behind all the same is closed at launch (`LeftBehindControls`) or by the next sign-in to its machine.
/// - A channel the protocol gave up on does not stop a master that still answers: signing in again
///   would ask for the password again. A master whose network died exits by its keepalive.
/// - Prompts of the sign-in (host key, password, code) go to `prompts` through askpass; channels
///   never prompt.
package actor SSHConnection: RemoteLink, RemoteShell {
    private let target: SSHTarget
    private let command: RemoteCommand
    private let options: SSHOptions
    private let directory: PrivateDirectory
    private let askpass: AskpassServer
    private let prompts: AskpassHandler
    /// The master Drakkar started, while it runs.
    private var ownControl: SSHProcess?
    /// Closes the master when the app goes without stopping it: `sh` waiting for the end of a pipe only the app
    /// holds open.
    private var ownWatcher: SSHProcess?
    /// The socket of the master in use.
    private var controlPath: String?
    /// Whether the master in use is the user's.
    package private(set) var usesUsersControl = false
    /// Counts `close()` calls, so a sign-in that a close overtook does not keep its master.
    private var generation = 0
    /// The user's master that a channel timed out through, by socket and process: not used again.
    private var passedOver: PassedOver?
    /// Whether a sign-in runs: the next waits its turn, as two at once would start two masters on one socket.
    private var signingIn = false
    /// The sign-ins waiting their turn, in order; each is resumed with whether it got it.
    private var signInQueue: [(id: UInt64, turn: CheckedContinuation<Bool, Never>)] = []
    private var nextSignIn: UInt64 = 0
    private static let log = DrakkarLog(.remote)

    /// Creates the link; nothing runs until `open()`.
    ///
    /// - Parameters:
    ///   - target: The machine.
    ///   - command: What the channel runs on the machine: `drakkar-host proxy --stdio` of this build.
    ///   - options: The ssh program, config and timings.
    ///   - directory: The private folder for control sockets.
    ///   - askpass: Where ssh's prompts arrive.
    ///   - prompts: Shows a prompt of this machine and waits for the user.
    package init(
        target: SSHTarget,
        command: RemoteCommand,
        options: SSHOptions = SSHOptions(),
        directory: PrivateDirectory,
        askpass: AskpassServer,
        prompts: @escaping AskpassHandler
    ) {
        self.target = target
        self.command = command
        self.options = options
        self.directory = directory
        self.askpass = askpass
        self.prompts = prompts
    }

    // MARK: - Link

    package func open(interactive: Bool) async throws(SSHFailure) -> any HostTransport {
        let controlPath = try await signIn(interactive: interactive)
        let arguments = SSHArguments.channel(target, options, controlPath: controlPath, command: command)
        do {
            return SSHTransport(
                process: try SSHProcess(
                    executable: options.executable,
                    arguments: arguments,
                    environment: Self.environment(),
                    stdio: true
                )
            )
        } catch {
            throw .local(error)
        }
    }

    package func ended(_ transport: any HostTransport) async -> SSHFailure? {
        guard let transport = transport as? SSHTransport else { return nil }
        // Closing a channel stops its ssh within two seconds, so the exit comes after the mark.
        let status = await transport.process.status(waitingUpTo: .seconds(3))
        guard let status, !transport.closedHere else {
            // The protocol gave up on a channel that was still open: the handshake or the heartbeat
            // went unanswered.
            transport.process.terminate()
            await controlTimedOut()
            return .timedOut
        }
        return Self.channelFailure(
            status: status,
            stderr: await transport.process.stderrText(waitingUpTo: .seconds(1))
        )
    }

    /// Why a channel's ssh exited by itself; `nil` when the host closed it.
    ///
    /// Only the master signs in: a channel that finds its socket gone connects by itself under
    /// BatchMode and is refused, which says nothing about the user's keys, so ssh's own errors here
    /// are retried.
    static func channelFailure(status: Int32, stderr: String) -> SSHFailure? {
        if status == 0 { return nil }
        let failure = SSHFailure.classify(status: status, stderr: stderr, promptCancelled: false)
        if status == 255, !failure.retriesOnItsOwn {
            return .failed(stderr.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n"))
        }
        return failure
    }

    package func isHealthy() async -> Bool {
        guard let controlPath else { return false }
        return await controlProcess(controlPath) != nil
    }

    package func close() async {
        generation += 1
        await stopOwnControl()
    }

    // MARK: - Commands

    package func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure)
        -> RemoteRun
    {
        let controlPath = try await signIn(interactive: false)
        let process: SSHProcess
        do {
            process = try SSHProcess(
                executable: options.executable,
                arguments: SSHArguments.channel(target, options, controlPath: controlPath, command: command),
                environment: Self.environment(),
                stdio: true
            )
        } catch {
            throw .local(error)
        }
        let timedOut = Shared(false)
        let timer = limit.map { limit in
            Task {
                try await Task.sleep(for: limit)
                timedOut.withLock { $0 = true }
                process.terminate(grace: .seconds(1))
            }
        }
        defer { timer?.cancel() }
        let run = await withTaskCancellationHandler {
            // A command that ends before it read all of its input leaves the rest unwritten: its output tells why.
            try? await process.write(input)
            await process.closeInput()
            var output: [UInt8] = []
            for await chunk in process.output {
                output += chunk
            }
            return RemoteRun(
                status: await process.status(),
                output: String(printed: output),
                errors: await process.stderrText(waitingUpTo: .seconds(1))
            )
        } onCancel: {
            process.terminate(grace: .seconds(1))
        }
        if Task.isCancelled { throw .cancelled }
        if timedOut.withLock({ $0 }) { throw .timedOut }
        // 255 is ssh's own error: the commands Drakkar runs never exit with it.
        if run.status == 255 { throw Self.channelFailure(status: run.status, stderr: run.errors) ?? .failed("") }
        return run
    }

    // MARK: - Control connection

    /// What ssh makes of the target with the user's config.
    ///
    /// - Returns: The resolved config.
    /// - Throws: `SSHFailure.local` when `ssh -G` fails, as it does for a config with errors.
    package func resolve() async throws(SSHFailure) -> ResolvedSSHConfig {
        let run = try await Self.run(options.executable, SSHArguments.resolve(target, options))
        guard run.status == 0, let resolved = ResolvedSSHConfig(parsing: run.output) else {
            throw .local(.unreadableConfig(run.errors))
        }
        return resolved
    }

    /// Makes sure a master is up, signing in when none is.
    ///
    /// One sign-in runs at a time: the next waits, then finds the master the one before it started.
    ///
    /// - Parameter interactive: Whether prompts may reach the user; otherwise one ends the sign-in
    ///   with `.signInNeeded`.
    /// - Returns: The master's control socket.
    /// - Throws: `SSHFailure` when the sign-in fails or the task is cancelled.
    @discardableResult
    package func signIn(interactive: Bool = true) async throws(SSHFailure) -> String {
        let started = generation
        guard await takeSignInTurn() else { throw .cancelled }
        defer { passSignInTurn() }
        // Re-check after await: a close() while it waited wins.
        guard generation == started else { throw .cancelled }
        return try await signInInTurn(interactive: interactive, started: started)
    }

    /// How many sign-ins wait for the one that runs.
    var signInsWaiting: Int { signInQueue.count }

    /// Waits until no other sign-in runs.
    ///
    /// - Returns: Whether the turn is this task's; `false` when the task was cancelled while it waited.
    private func takeSignInTurn() async -> Bool {
        guard signingIn else {
            signingIn = true
            return true
        }
        let id = nextSignIn
        nextSignIn += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { signInQueue.append((id, $0)) }
        } onCancel: {
            Task { await self.leaveSignInQueue(id) }
        }
    }

    private func passSignInTurn() {
        if signInQueue.isEmpty {
            signingIn = false
        } else {
            signInQueue.removeFirst().turn.resume(returning: true)
        }
    }

    private func leaveSignInQueue(_ id: UInt64) {
        guard let index = signInQueue.firstIndex(where: { $0.id == id }) else { return }
        signInQueue.remove(at: index).turn.resume(returning: false)
    }

    private func signInInTurn(interactive: Bool, started: Int) async throws(SSHFailure) -> String {
        if let controlPath, await controlProcess(controlPath) != nil { return controlPath }
        await stopOwnControl()
        controlPath = nil
        let resolved = try await resolve()
        if let userPath = resolved.controlPath, Self.isTrustedSocket(userPath),
            let pid = await controlProcess(userPath), passedOver != PassedOver(path: userPath, pid: pid)
        {
            // Re-check after await: a close() during the look wins.
            guard generation == started else { throw .cancelled }
            usesUsersControl = true
            controlPath = userPath
            return userPath
        }
        usesUsersControl = false
        let ownPath = directory.file(ControlSocketName.of(target, options))
        if let pid = await controlProcess(ownPath) {
            // One an earlier Drakkar left behind is closed: a master is never left without its app.
            guard pid > 0, LeftBehindControls.isLeftBehind(pid) else {
                controlPath = ownPath
                return ownPath
            }
            let exit = try? await Self.run(options.executable, SSHArguments.control("exit", controlPath: ownPath))
            if exit?.status != 0 {
                // Its socket goes below: a master that did not exit would stay signed in where no one finds it. Its
                // parent is launchd, looked at a moment ago, so the pid is still its.
                Self.log.error("ssh control connection \(pid) left behind did not exit; stopping it")
                kill(pid, SIGTERM)
            }
        }
        unlink(ownPath)
        let control = try await startControl(
            at: ownPath,
            resolved: resolved,
            interactive: interactive,
            started: started
        )
        ownControl = control
        ownWatcher = Self.watcher(of: ownPath, ssh: options.executable)
        controlPath = ownPath
        Self.log.info("ssh control connection \(control.processIdentifier) is up")
        return ownPath
    }

    /// Starts Drakkar's master and waits until it answers on its socket or exits.
    private func startControl(
        at path: String,
        resolved: ResolvedSSHConfig,
        interactive: Bool,
        started: Int
    ) async throws(SSHFailure) -> SSHProcess {
        let refusedQuietly = Shared(false)
        let quiet: AskpassHandler = { @Sendable _ in
            refusedQuietly.withLock { $0 = true }
            return .cancel
        }
        let session = askpass.register(interactive ? prompts : quiet)
        defer { session.end() }
        let control: SSHProcess
        do {
            control = try SSHProcess(
                executable: options.executable,
                arguments: SSHArguments.controlConnection(target, options, controlPath: path, resolved: resolved),
                environment: Self.environment().merging(session.environment) { $1 },
                stdio: false
            )
        } catch {
            throw .local(error)
        }
        session.onCancel {
            control.terminate()
            _ = await control.status(waitingUpTo: .seconds(3))
        }
        // No deadline: the user may take a while over a password; ConnectTimeout bounds the network
        // and the server bounds the sign-in.
        while true {
            if control.hasExited {
                let status = await control.status()
                if refusedQuietly.withLock({ $0 }) { throw .signInNeeded }
                throw SSHFailure.classify(
                    status: status,
                    stderr: await control.stderrText(waitingUpTo: .seconds(1)),
                    promptCancelled: session.promptCancelled
                )
            }
            if access(path, F_OK) == 0, await controlProcess(path) != nil { break }
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                control.terminate()
                throw .cancelled
            }
        }
        // Re-check after await: a close() during the sign-in wins.
        guard generation == started else {
            control.terminate()
            throw .cancelled
        }
        return control
    }

    /// A channel through the master in use timed out: the user's master is passed over from now on;
    /// Drakkar's own is stopped only if it no longer answers.
    private func controlTimedOut() async {
        guard let path = controlPath else { return }
        let pid = await controlProcess(path)
        if usesUsersControl {
            if let pid { passedOver = PassedOver(path: path, pid: pid) }
            controlPath = nil
            usesUsersControl = false
        } else if pid == nil || ownControl?.hasExited == true {
            await stopOwnControl()
        }
    }

    /// Stops Drakkar's master, if this connection started the one in use; the user's master, and one another
    /// connection to the same target started on the same socket, are left alone.
    private func stopOwnControl() async {
        guard let path = controlPath, !usesUsersControl else { return }
        controlPath = nil
        guard let control = ownControl else { return }
        ownControl = nil
        ownWatcher?.terminate()
        ownWatcher = nil
        _ = try? await Self.run(options.executable, SSHArguments.control("exit", target, options, controlPath: path))
        control.terminate()
        unlink(path)
    }

    /// The watcher of a master: when the app's end of its stdin closes, it runs `ssh -O exit` on the master's
    /// socket, which needs no process id that could have been reused by then.
    ///
    /// - Returns: The watcher; `nil` when it does not start, and the master then goes with the app only at the
    ///   next launch.
    static func watcher(of controlPath: String, ssh: String) -> SSHProcess? {
        do {
            return try SSHProcess(
                executable: "/bin/sh",
                arguments: ["-c", "read -r line; exec \"$@\" >/dev/null 2>&1", "drakkar-control-watcher", ssh]
                    + SSHArguments.control("exit", controlPath: controlPath),
                environment: environment(),
                stdio: true
            )
        } catch {
            log.error("No watcher for the ssh control connection", error: error)
            return nil
        }
    }

    /// The process id of the master listening on `controlPath`, `nil` when none answers.
    private func controlProcess(_ controlPath: String) async -> Int32? {
        let arguments = SSHArguments.control("check", target, options, controlPath: controlPath)
        guard let run = try? await Self.run(options.executable, arguments), run.status == 0 else { return nil }
        return Self.processIdentifier(checked: run.errors)
    }

    /// The process id of the master listening on `controlPath`, asked without a machine's config; `nil` when none
    /// answers.
    static func controlProcess(at controlPath: String, ssh: String) async -> Int32? {
        let arguments = SSHArguments.control("check", controlPath: controlPath)
        guard let run = try? await run(ssh, arguments), run.status == 0 else { return nil }
        return processIdentifier(checked: run.errors)
    }

    /// The process id in what `ssh -O check` printed: `Master running (pid=1234)`; 0 for a master that answers
    /// without it.
    private static func processIdentifier(checked errors: String) -> Int32 {
        guard let start = errors.firstRange(of: "(pid=")?.upperBound, let end = errors[start...].firstIndex(of: ")")
        else { return 0 }
        return Int32(errors[start..<end]) ?? 0
    }

    /// Whether a control socket of the user's config is safe to send through: a socket of this user
    /// in a folder others cannot write, or whose sticky bit keeps them from replacing it.
    static func isTrustedSocket(_ path: String) -> Bool {
        var socket = stat()
        var folder = stat()
        let parent = URL(filePath: path).deletingLastPathComponent().path(percentEncoded: false)
        guard lstat(path, &socket) == 0, socket.st_mode & S_IFMT == S_IFSOCK, socket.st_uid == getuid(),
            stat(parent, &folder) == 0
        else { return false }
        return folder.st_mode & 0o022 == 0 || folder.st_mode & S_ISVTX != 0
    }

    // MARK: - Runs

    /// The process's environment for ssh; prompts only where a session adds askpass.
    private static func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS_REQUIRE"] = "never"
        return environment.filter { !$0.key.hasPrefix("DRAKKAR_ASKPASS_") && $0.key != "SSH_ASKPASS" }
    }

    /// How long `ssh -G` or `ssh -O` may take: neither connects, so a slow one is stuck.
    static let shortRunLimit: Duration = .seconds(5)

    /// Runs a short ssh command that neither connects nor prompts; it is stopped after
    /// `shortRunLimit` or when the task is cancelled.
    static func run(_ executable: String, _ arguments: [String]) async throws(SSHFailure) -> ShortRun {
        let process: SSHProcess
        do {
            process = try SSHProcess(
                executable: executable,
                arguments: arguments,
                environment: environment(),
                stdio: true
            )
        } catch {
            throw .local(error)
        }
        let limit = Task {
            try await Task.sleep(for: shortRunLimit)
            process.terminate(grace: .seconds(1))
        }
        defer { limit.cancel() }
        return await withTaskCancellationHandler {
            await process.closeInput()
            var output: [UInt8] = []
            for await chunk in process.output {
                output += chunk
            }
            let status = await process.status()
            return ShortRun(
                status: status,
                output: String(printed: output),
                errors: await process.stderrText(waitingUpTo: .seconds(1))
            )
        } onCancel: {
            process.terminate(grace: .seconds(1))
        }
    }
}

/// How a short ssh command ended.
struct ShortRun {
    var status: Int32
    var output: String
    var errors: String
}

/// A user's master Drakkar no longer uses: its socket and the process that answered there.
private struct PassedOver: Equatable {
    var path: String
    var pid: Int32
}
