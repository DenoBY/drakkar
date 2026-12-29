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

    /// Checks the link's own part of the way, such as whether its master still runs, after the Mac woke or the
    /// network changed; the client then PINGs the host over the whole way.
    ///
    /// - Returns: Whether it is still up; `false` makes the client reconnect at once.
    func isHealthy() async -> Bool

    /// Closes a master over a dead network, which looks healthy until its keepalives give up a quarter of a minute
    /// later; the user's own, and one whose sign-in asked the user, stay.
    ///
    /// - Parameter answers: The last look at the host, taken only before a close.
    /// - Returns: Whether the host answered it.
    func giveUpSilentControl(unless answers: @Sendable () async -> Bool) async -> Bool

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
///   would ask for the password again. A master whose network died exits by its keepalive, or sooner by
///   `giveUpSilentControl(unless:)`.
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
    private var ownControlAskedTheUser = false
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

    /// Why a channel's ssh, or a command's, exited by itself; `nil` for status 0, as when the host closed the channel.
    ///
    /// Only the master signs in: a channel whose master is gone connects by itself under BatchMode, and what refuses
    /// it there says nothing about the keys or the host key the master signed in with, so ssh's own errors here are
    /// retried; the next attempt signs in with a master again.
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
        if case .running = await control(at: controlPath) { return true }
        return false
    }

    package func giveUpSilentControl(unless answers: @Sendable () async -> Bool) async -> Bool {
        guard let silent = ownControl, !ownControlAskedTheUser else { return false }
        if await answers() { return true }
        // Out of turn it would remove the socket of a master a sign-in starts meanwhile.
        guard await takeSignInTurn() else { return false }
        defer { passSignInTurn() }
        guard ownControl === silent else { return false }
        Self.log.notice("ssh control connection \(silent.processIdentifier) carries nothing any more; closing it")
        await stopOwnControl()
        return false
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
        let stopped = Shared(false)
        let moved = Shared(ContinuousClock.now)
        let timer = Self.stop(process, after: limit, orIdleFor: options.idleLimit, since: moved, noting: stopped)
        let run = await withTaskCancellationHandler {
            await Self.write(input, to: process, noting: moved)
            await process.closeInput()
            var output: [UInt8] = []
            for await chunk in process.output {
                output += chunk
                moved.withLock { $0 = .now }
            }
            return RemoteRun(
                status: await process.status(),
                output: String(printed: output),
                errors: await process.stderrText(waitingUpTo: .seconds(1))
            )
        } onCancel: {
            process.terminate(grace: .seconds(1))
        }
        // A command that ended well just as the time ran out did not time out.
        let timedOut = run.status != 0 && stopped.withLock { $0 }
        timer.cancel()
        if Task.isCancelled { throw .cancelled }
        if timedOut { throw .timedOut }
        // 255 is ssh's own error: the commands Drakkar runs never exit with it.
        if run.status == 255 { throw Self.channelFailure(status: run.status, stderr: run.errors) ?? .failed("") }
        return run
    }

    /// How much of a command's input goes to ssh at a time: each piece written counts as the run moving.
    private static let inputChunk = 64 << 10

    /// Stops a command's ssh once `limit` passed, or without a limit once no byte moved for `idleLimit`, and notes it
    /// in `stopped`; cancelling the task keeps it running.
    private static func stop(
        _ process: SSHProcess,
        after limit: Duration?,
        orIdleFor idleLimit: Duration,
        since moved: Shared<ContinuousClock.Instant>,
        noting stopped: Shared<Bool>
    ) -> Task<Void, Never> {
        Task {
            if let limit {
                guard (try? await Task.sleep(for: limit)) != nil else { return }
            } else {
                while true {
                    let last = moved.withLock { $0 }
                    guard (try? await Task.sleep(until: last + idleLimit, clock: .continuous)) != nil else { return }
                    if moved.withLock({ $0 }) == last { break }
                }
            }
            stopped.withLock { $0 = true }
            process.terminate(grace: .seconds(1))
        }
    }

    /// Writes a command's input piece by piece, noting each in `moved`.
    ///
    /// A command that ends before it read all of its input leaves the rest unwritten: its output tells why.
    private static func write(_ input: [UInt8], to process: SSHProcess, noting moved: Shared<ContinuousClock.Instant>)
        async
    {
        var written = 0
        while written < input.count {
            let end = min(written + inputChunk, input.count)
            guard (try? await process.write(Array(input[written..<end]))) != nil else { return }
            moved.withLock { $0 = .now }
            written = end
        }
    }

    // MARK: - Control connection

    /// What ssh makes of the target with the user's config.
    ///
    /// - Returns: The resolved config.
    /// - Throws: `SSHFailure.local` when `ssh -G` fails, as it does for a config with errors; `.timedOut` when it
    ///   does not end in time, as with a `Match exec` that hangs for a while, which trying again may get past.
    package func resolve() async throws(SSHFailure) -> ResolvedSSHConfig {
        let run = try await Self.run(
            options.executable,
            SSHArguments.resolve(target, options),
            limit: options.shortRunLimit
        )
        if run.timedOut { throw .timedOut }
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
        if let controlPath {
            let check = await control(at: controlPath)
            try stillWanted(started)
            switch check {
            case .running: return controlPath
            // A master that does not answer in time may still carry channels: it stays, and the next attempt looks
            // again.
            case .silent: throw .timedOut
            case .gone: break
            }
        }
        await stopOwnControl()
        controlPath = nil
        let resolved = try await resolve()
        try stillWanted(started)
        if let userPath = resolved.controlPath, Self.isTrustedSocket(userPath),
            case .running(let pid) = await control(at: userPath), passedOver != PassedOver(path: userPath, pid: pid)
        {
            try stillWanted(started)
            usesUsersControl = true
            controlPath = userPath
            return userPath
        }
        try stillWanted(started)
        usesUsersControl = false
        let ownPath = directory.file(ControlSocketName.of(target, options))
        switch await control(at: ownPath) {
        case .gone:
            break
        case .silent:
            // Another master on the socket: a new one would take its name while it is still signed in.
            throw .timedOut
        case .running(let pid):
            try stillWanted(started)
            // One an earlier Drakkar left behind is closed: a master is never left without its app.
            guard pid > 0, LeftBehindControls.isLeftBehind(pid) else {
                controlPath = ownPath
                return ownPath
            }
            await closeLeftBehind(pid, at: ownPath)
            try stillWanted(started)
        }
        unlink(ownPath)
        let (control, askedTheUser) = try await startControl(
            at: ownPath,
            resolved: resolved,
            interactive: interactive,
            started: started
        )
        ownControl = control
        ownControlAskedTheUser = askedTheUser
        ownWatcher = Self.watcher(of: ownPath, ssh: options.executable)
        controlPath = ownPath
        Self.log.info("ssh control connection \(control.processIdentifier) is up")
        return ownPath
    }

    /// Throws `.cancelled` when a `close()` or the caller's cancel came during the sign-in's last await.
    private func stillWanted(_ started: Int) throws(SSHFailure) {
        if generation != started || Task.isCancelled { throw .cancelled }
    }

    /// Closes a master an earlier Drakkar left on this connection's socket; one that does not exit when asked is
    /// stopped, as its socket goes next and it would stay signed in where no one finds it.
    private func closeLeftBehind(_ pid: Int32, at path: String) async {
        guard let start = LeftBehindControls.start(of: pid) else { return }
        let exit = try? await Self.run(
            options.executable,
            SSHArguments.control("exit", controlPath: path),
            limit: options.shortRunLimit
        )
        guard exit?.status != 0 else { return }
        Self.log.error("ssh control connection \(pid) left behind did not exit; stopping it")
        LeftBehindControls.stop(pid, start: start)
    }

    /// Starts Drakkar's master and waits until it answers on its socket or exits.
    private func startControl(
        at path: String,
        resolved: ResolvedSSHConfig,
        interactive: Bool,
        started: Int
    ) async throws(SSHFailure) -> (control: SSHProcess, askedTheUser: Bool) {
        let hasAsked = Shared(false)
        let prompts = prompts
        let session = askpass.register { @Sendable prompt in
            hasAsked.withLock { $0 = true }
            return interactive ? await prompts(prompt) : .cancel
        }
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
                if !interactive, hasAsked.withLock({ $0 }) { throw .signInNeeded }
                throw SSHFailure.classify(
                    status: status,
                    stderr: await control.stderrText(waitingUpTo: .seconds(1)),
                    promptCancelled: session.promptCancelled
                )
            }
            if access(path, F_OK) == 0, case .running = await self.control(at: path) { break }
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
        return (control, hasAsked.withLock { $0 })
    }

    /// A channel through the master in use timed out: the user's master is passed over from now on;
    /// Drakkar's own is stopped only if it no longer answers.
    private func controlTimedOut() async {
        guard let path = controlPath else { return }
        let check = await control(at: path)
        // Re-check after await: a close() or a sign-in may have changed the master meanwhile.
        guard controlPath == path else { return }
        if usesUsersControl {
            if case .running(let pid) = check { passedOver = PassedOver(path: path, pid: pid) }
            controlPath = nil
            usesUsersControl = false
        } else if check == .gone || ownControl?.hasExited == true {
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
        _ = try? await Self.run(
            options.executable,
            SSHArguments.control("exit", target, options, controlPath: path),
            limit: options.shortRunLimit
        )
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

    /// What `ssh -O check` tells of the master listening on `controlPath`.
    private func control(at controlPath: String) async -> ControlCheck {
        let arguments = SSHArguments.control("check", target, options, controlPath: controlPath)
        guard let run = try? await Self.run(options.executable, arguments, limit: options.shortRunLimit) else {
            return .gone
        }
        if run.status == 0 { return .running(Self.processIdentifier(checked: run.errors)) }
        return run.timedOut ? .silent : .gone
    }

    /// The process id of the master listening on `controlPath`, asked without a machine's config; `nil` when none
    /// answers in time.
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

    /// Runs a short ssh command that neither connects nor prompts; it is stopped after `limit` or when the task is
    /// cancelled.
    static func run(
        _ executable: String,
        _ arguments: [String],
        limit: Duration = SSHOptions().shortRunLimit
    ) async throws(SSHFailure) -> ShortRun {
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
        let stopped = Shared(false)
        let timer = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            stopped.withLock { $0 = true }
            process.terminate(grace: .seconds(1))
        }
        var run = await withTaskCancellationHandler {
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
        // A command that ended well just as the time ran out did not time out.
        run.timedOut = run.status != 0 && stopped.withLock { $0 }
        timer.cancel()
        return run
    }
}

/// How a short ssh command ended.
struct ShortRun {
    var status: Int32
    var output: String
    var errors: String
    /// Whether it was stopped for taking longer than its limit: it told nothing of the master or the config.
    var timedOut = false
}

/// What `ssh -O check` told of a control socket.
private enum ControlCheck: Equatable {
    /// A master answered, with its process id; 0 when it did not say.
    case running(Int32)
    /// No master answered: none listens there.
    case gone
    /// The check did not end in time: a master may listen there all the same.
    case silent
}

/// A user's master Drakkar no longer uses: its socket and the process that answered there.
private struct PassedOver: Equatable {
    var path: String
    var pid: Int32
}
