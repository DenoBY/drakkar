import Darwin
import Foundation
import os

/// Where ssh's prompts reach Drakkar: a Unix socket in the private folder and the helper ssh runs
/// as `SSH_ASKPASS`.
///
/// Each ssh launch registers a handler and gets a token in its environment; the helper sends the
/// token with the prompt, so a prompt reaches the window of the machine that asked. The answer goes
/// back to the helper once and is not kept anywhere.
package final class AskpassServer: Sendable {
    /// The socket's name in the private folder.
    static let socketName = "askpass.sock"
    /// The helper's name in the private folder.
    static let helperName = "askpass"
    /// The largest prompt text read: ssh's host key question is the longest, a few hundred bytes.
    static let textLimit = 4 * 1024
    /// The largest token or hint read; a longer one is not from the helper.
    static let fieldLimit = 64
    /// How long a helper may take to send its request.
    static let readTimeout: Duration = .seconds(2)
    /// Connections read at once; more wait in the listen queue or are refused.
    static let readingLimit = 4

    /// The helper ssh runs with the prompt as its argument.
    ///
    /// It prints the answer, or exits 1 when the user dismissed the prompt. Request:
    /// `token NUL hint NUL text NUL`; reply: `y` and the answer, or `n`.
    static let helperScript = """
        #!/bin/sh
        reply=$(printf '%s\\0%s\\0%s\\0' "$DRAKKAR_ASKPASS_TOKEN" "${SSH_ASKPASS_PROMPT-}" "$1" \\
            | /usr/bin/nc -U "$DRAKKAR_ASKPASS_SOCKET") || exit 1
        case $reply in
        y*) printf '%s\\n' "${reply#y}" ;;
        *) exit 1 ;;
        esac

        """

    private let directory: PrivateDirectory
    /// The helper this server wrote, by device and inode: only it goes with the server.
    private let helper: FileIdentity
    private let source: any DispatchSourceRead
    private let io = DispatchQueue(label: "dev.drakkar.askpass", attributes: .concurrent)
    private let registrations = Shared<[String: Registration]>([:])
    private let reading = Shared(0)
    private let closed: Shared<Closing>
    private static let log = Logger(subsystem: "dev.drakkar", category: "ssh")

    /// Writes the helper and starts listening in `directory`.
    ///
    /// - Parameter directory: The private folder of this data folder; a socket left there by a run
    ///   that crashed is replaced.
    /// - Returns: The server.
    /// - Throws: `SSHError.askpassUnavailable` when the helper or the socket cannot be set up.
    package static func start(in directory: PrivateDirectory) throws(SSHError) -> AskpassServer {
        let helper = try writeHelper(to: directory.file(helperName))
        let path = directory.file(socketName)
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw .socketPathTooLong(path) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw .askpassUnavailable(lastError()) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        unlink(path)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(descriptor, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var own = stat()
        guard bound == 0, chmod(path, 0o600) == 0, lstat(path, &own) == 0, listen(descriptor, 16) == 0,
            fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
        else {
            let reason = lastError()
            close(descriptor)
            throw .askpassUnavailable(reason)
        }
        let source = DispatchSource.makeReadSource(
            fileDescriptor: descriptor,
            queue: DispatchQueue(label: "dev.drakkar.askpass.accept")
        )
        let closed = Shared(Closing())
        let server = AskpassServer(directory: directory, helper: helper, source: source, closed: closed)
        source.setEventHandler { [weak server] in
            while true {
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { return }
                guard let server else {
                    close(connection)
                    continue
                }
                server.io.async { server.serve(connection) }
            }
        }
        let (device, inode) = (own.st_dev, own.st_ino)
        source.setCancelHandler {
            close(descriptor)
            // Only this server's socket: a file put there since is someone else's.
            FileIdentity(device: device, inode: inode).unlink(path)
            let waiters = closed.withLock { closing in
                closing.done = true
                defer { closing.waiters = [] }
                return closing.waiters
            }
            for waiter in waiters {
                waiter.resume()
            }
        }
        source.activate()
        return server
    }

    private init(
        directory: PrivateDirectory,
        helper: FileIdentity,
        source: any DispatchSourceRead,
        closed: Shared<Closing>
    ) {
        self.directory = directory
        self.helper = helper
        self.source = source
        self.closed = closed
    }

    deinit {
        source.cancel()
    }

    /// Stops listening and returns once the socket and the helper are gone; prompts still on screen are cancelled.
    package func stop() async {
        source.cancel()
        let ended = registrations.withLock { registrations in
            defer { registrations = [:] }
            return Array(registrations.values)
        }
        for registration in ended {
            registration.cancelPrompts()
        }
        await withCheckedContinuation { continuation in
            let done = closed.withLock { closing in
                if !closing.done { closing.waiters.append(continuation) }
                return closing.done
            }
            if done { continuation.resume() }
        }
        helper.unlink(directory.file(Self.helperName))
    }

    /// Registers the prompts of one ssh launch.
    ///
    /// - Parameter handler: Shows a prompt and waits for the user.
    /// - Returns: The launch's session: its environment for ssh, and whether a prompt was dismissed.
    package func register(_ handler: @escaping AskpassHandler) -> AskpassSession {
        var generator = SystemRandomNumberGenerator()
        let token = (0..<4).map { _ in String(generator.next() as UInt32, radix: 16) }.joined(separator: "-")
        let registration = Registration(handler: handler)
        registrations.withLock { $0[token] = registration }
        let environment = [
            "SSH_ASKPASS": directory.file(Self.helperName),
            "SSH_ASKPASS_REQUIRE": "force",
            "DRAKKAR_ASKPASS_SOCKET": directory.file(Self.socketName),
            "DRAKKAR_ASKPASS_TOKEN": token,
        ]
        return AskpassSession(environment: environment, registration: registration) { [weak self] in
            self?.registrations.withLock { _ = $0.removeValue(forKey: token) }
        }
    }

    // MARK: - Connections

    /// Reads one prompt, asks the handler and writes the answer; runs on `io`, where blocking is allowed.
    private func serve(_ descriptor: Int32) {
        let admitted = reading.withLock { count in
            guard count < Self.readingLimit else { return false }
            count += 1
            return true
        }
        guard admitted else {
            close(descriptor)
            return
        }
        defer { reading.withLock { $0 -= 1 } }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        // The accepted socket inherits O_NONBLOCK from the listener on macOS: reads wait with poll instead.
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK)
        var on: Int32 = 1
        // A helper that ssh killed must not kill Drakkar with SIGPIPE.
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var peerUser: uid_t = 0
        var peerGroup: gid_t = 0
        var reader = FieldReader(descriptor: descriptor, deadline: .now + Self.readTimeout)
        // The token comes first: a connection without a live one is refused before the rest is read.
        guard getpeereid(descriptor, &peerUser, &peerGroup) == 0, peerUser == getuid(),
            let token = reader.field(limit: Self.fieldLimit)
        else {
            close(descriptor)
            return
        }
        guard let registration = registrations.withLock({ $0[String(printed: token)] }) else {
            Self.log.notice("askpass prompt with an unknown token")
            _ = Self.write(Array("n".utf8), to: descriptor)
            close(descriptor)
            return
        }
        guard let hint = reader.field(limit: Self.fieldLimit), let text = reader.field(limit: Self.textLimit) else {
            close(descriptor)
            return
        }
        let prompt = AskpassPrompt(text: String(printed: text), hint: String(printed: hint))
        registration.ask(prompt, over: PromptConnection(descriptor: descriptor))
    }

    fileprivate static func write(_ bytes: [UInt8], to descriptor: Int32) -> Bool {
        var offset = 0
        while offset < bytes.count {
            let count = bytes[offset...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            guard count > 0 else { return false }
            offset += count
        }
        return true
    }

    private static func writeHelper(to path: String) throws(SSHError) -> FileIdentity {
        let temporary = path + ".new"
        unlink(temporary)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o700)
        guard descriptor >= 0 else { throw .askpassUnavailable(lastError()) }
        let written = write(Array(helperScript.utf8), to: descriptor)
        var info = stat()
        let identified = fstat(descriptor, &info) == 0
        close(descriptor)
        guard written, identified, rename(temporary, path) == 0 else {
            unlink(temporary)
            throw .askpassUnavailable(lastError())
        }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private static func lastError() -> String {
        String(cString: strerror(errno))
    }
}

/// A file as the device and inode it had when this process made it: a file put at its path since is someone else's.
struct FileIdentity: Sendable, Hashable {
    let device: dev_t
    let inode: ino_t

    /// Removes the file at `path` when it is still this one.
    func unlink(_ path: String) {
        var now = stat()
        if lstat(path, &now) == 0, now.st_dev == device, now.st_ino == inode { Darwin.unlink(path) }
    }
}

/// The prompts of one ssh launch.
package final class AskpassSession: Sendable {
    /// What ssh's environment needs so its prompts come to this session.
    package let environment: [String: String]
    private let registration: Registration
    private let unregister: @Sendable () -> Void

    fileprivate init(
        environment: [String: String],
        registration: Registration,
        unregister: @escaping @Sendable () -> Void
    ) {
        self.environment = environment
        self.registration = registration
        self.unregister = unregister
    }

    deinit {
        end()
    }

    /// Sets what stops the ssh that asks, run when the user dismisses a prompt and before ssh gets
    /// the refusal: OpenSSH takes a failed askpass for an empty answer and asks again.
    package func onCancel(_ action: @escaping @Sendable () async -> Void) {
        registration.setCancelAction(action)
    }

    /// Whether the user dismissed one of the prompts: ssh's failure is then the user's choice.
    package var promptCancelled: Bool {
        registration.promptCancelled
    }

    /// Ends the session: later prompts with its token get no handler, and prompts on screen are
    /// cancelled, since the ssh that asked is gone.
    package func end() {
        unregister()
        registration.cancelPrompts()
    }
}

/// A launch's handler and the prompts it is showing.
private final class Registration: Sendable {
    let handler: AskpassHandler
    private let state = Shared(State())

    private struct State {
        var cancelled = false
        var ended = false
        var cancelAction: (@Sendable () async -> Void)?
        var prompts: [ObjectIdentifier: Task<Void, Never>] = [:]
    }

    func setCancelAction(_ action: @escaping @Sendable () async -> Void) {
        state.withLock { $0.cancelAction = action }
    }

    init(handler: @escaping AskpassHandler) {
        self.handler = handler
    }

    var promptCancelled: Bool {
        state.withLock { $0.cancelled }
    }

    /// Shows the prompt and writes the answer to the helper.
    ///
    /// A session that ended, or whose user dismissed a prompt, answers `n` at once: the user said no
    /// to this sign-in, and ssh's next question must not bring the window back.
    ///
    /// The helper half-closes its socket once it has sent the prompt, so its going away cannot be
    /// told from the socket: a prompt on screen ends with the session, when its ssh exits or signs in.
    func ask(_ prompt: AskpassPrompt, over connection: PromptConnection) {
        let key = ObjectIdentifier(connection)
        let handler = handler
        let started = state.withLock { state in
            guard !state.ended, !state.cancelled else { return false }
            state.prompts[key] = Task { [weak self] in
                let answer = await handler(prompt)
                if case .cancel = answer, !Task.isCancelled {
                    let action = self?.state.withLock { state in
                        state.cancelled = true
                        return state.cancelAction
                    }
                    await action??()
                }
                connection.reply(answer)
                _ = self?.state.withLock { $0.prompts.removeValue(forKey: key) }
            }
            return true
        }
        if !started { connection.reply(.cancel) }
    }

    func cancelPrompts() {
        let prompts = state.withLock { state in
            state.ended = true
            defer { state.prompts = [:] }
            return Array(state.prompts.values)
        }
        for task in prompts {
            task.cancel()
        }
    }
}

/// The helper's connection while its prompt is on screen; the reply closes it.
private final class PromptConnection: Sendable {
    private let descriptor: Shared<Int32?>

    init(descriptor: Int32) {
        self.descriptor = Shared(descriptor)
    }

    deinit {
        reply(.cancel)
    }

    func reply(_ answer: AskpassAnswer) {
        let bytes: [UInt8] =
            switch answer {
            // A line break would end the answer early for ssh; it is never part of a password.
            case .text(let text): Array(("y" + text.filter { !$0.isNewline }).utf8)
            case .cancel: Array("n".utf8)
            }
        descriptor.withLock { descriptor in
            guard let open = descriptor else { return }
            _ = AskpassServer.write(bytes, to: open)
            close(open)
            descriptor = nil
        }
    }
}

/// Whether the listening socket is closed, and who waits for it.
private struct Closing {
    var done = false
    var waiters: [CheckedContinuation<Void, Never>] = []
}

/// Reads NUL-terminated fields from the helper until a deadline.
private struct FieldReader {
    let descriptor: Int32
    let deadline: ContinuousClock.Instant
    private var buffer: [UInt8] = []

    init(descriptor: Int32, deadline: ContinuousClock.Instant) {
        self.descriptor = descriptor
        self.deadline = deadline
    }

    /// The next field without its NUL; `nil` when it is longer than `limit`, the helper closed or
    /// the deadline passed.
    mutating func field(limit: Int) -> [UInt8]? {
        var chunk = [UInt8](repeating: 0, count: 1024)
        while true {
            if let end = buffer.firstIndex(of: 0) {
                let field = Array(buffer[..<end])
                buffer.removeFirst(end + 1)
                return field.count <= limit ? field : nil
            }
            guard buffer.count <= limit else { return nil }
            let left = deadline - .now
            guard left > .zero else { return nil }
            let (seconds, attoseconds) = left.components
            let milliseconds = Int32(clamping: seconds * 1000 + attoseconds / 1_000_000_000_000_000 + 1)
            var request = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&request, 1, milliseconds) > 0 else { return nil }
            let count = read(descriptor, &chunk, chunk.count)
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk.prefix(count))
        }
    }
}
