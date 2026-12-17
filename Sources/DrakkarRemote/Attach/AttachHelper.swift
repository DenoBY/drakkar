import Darwin
import DrakkarModel
import DrakkarProtocol
import Foundation

/// The work of `drakkar-remote attach`: one pane's session between the app's attach socket and a terminal.
///
/// - Input is read on a thread of its own and sent at once: it never waits behind output.
/// - Output is written on a queue of its own and confirmed once written, so the session sends no more than a
///   window ahead of what the surface took.
/// - A snapshot of a new epoch carries its own reset; output of an older epoch that comes after it is not
///   written.
/// - A dropped connection to the machine is the app's to mend; the helper sees only a pause.
package enum AttachHelper {
    /// Runs the helper until the session or the app's socket ends.
    ///
    /// - Parameters:
    ///   - socket: The app's attach socket.
    ///   - pane: The pane the app started the helper for.
    ///   - token: The pane's token.
    ///   - size: The surface's size when the app made the helper's command; the size of `output` wins when it is a
    ///     terminal: the surface may have laid out anew before it started the helper.
    ///   - input: The terminal's input; put in raw mode when it is a terminal.
    ///   - output: Where the session's bytes go.
    /// - Returns: 0 when the session ended, 1 when the app refused or went away.
    package static func run(
        socket: String,
        pane: String,
        token: String,
        size: TerminalSize,
        input: Int32 = STDIN_FILENO,
        output: Int32 = STDOUT_FILENO
    ) async -> Int32 {
        let transport: DescriptorTransport
        do {
            transport = try LocalSocket.dial(socket)
        } catch {
            let words = "drakkar-remote: the app's socket does not answer: \(ErrorText.of(error))\n"
            FileHandle.standardError.write(Data(words.utf8))
            return 1
        }
        let connection = FrameConnection(transport: transport, role: .client, configuration: .inMemory)
        await connection.start()
        let inputStream: UInt32 = 1
        let calls = HelperCalls(connection: connection)
        // Before the size is read: a SIGWINCH that comes meanwhile is not lost.
        let sizes = SurfaceSizes(of: output)
        defer { sizes.stop() }
        let opened = sizes.current ?? size
        guard
            let attachment = try? await calls.call(
                .attachOpen,
                AttachOpenParams(pane: pane, token: token, size: opened, inputStream: inputStream)
            )
        else {
            FileHandle.standardError.write(Data("drakkar-remote: the app does not know this pane\n".utf8))
            await connection.close()
            return 1
        }
        let raw = RawMode(input)
        defer { raw?.restore() }
        let stream = await connection.inboundStream(attachment.streamId).confirmedWhenProcessed
        readInput(from: input, to: connection, on: inputStream)
        let resizes = follow(sizes, after: opened, calls: calls)
        defer { resizes.cancel() }
        let ended = await write(stream, to: output)
        await connection.close()
        return ended ? 0 : 1
    }

    /// Writes the session's chunks, each confirmed once written.
    ///
    /// - Returns: True when the session ended, false when the app's socket did.
    private static func write(_ stream: InboundStream, to output: Int32) async -> Bool {
        let writer = DispatchQueue(label: "dev.drakkar.attach.output")
        var epoch: UInt32?
        do {
            for try await chunk in stream {
                if chunk.flags.contains(.end) { return true }
                if let current = epoch, chunk.epoch < current {
                    // Output of an epoch a snapshot already replaced.
                    await stream.processed(chunk)
                    continue
                }
                epoch = chunk.epoch
                let bytes = chunk.bytes
                // A snapshot's reset and contents, or live output, as they came.
                await withCheckedContinuation { continuation in
                    writer.async {
                        _ = writeAll(output, bytes)
                        continuation.resume()
                    }
                }
                await stream.processed(chunk)
            }
        } catch {
            return false
        }
        return false
    }

    /// Sends what is typed at once, on a thread of its own, until the input ends.
    private static func readInput(from input: Int32, to connection: FrameConnection, on stream: UInt32) {
        let thread = Thread {
            var offset: UInt64 = 0
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                let bytes = Array(buffer.prefix(count))
                guard
                    (try? connection.send(DataChunk(stream: stream, offset: offset, flags: .input, bytes: bytes)))
                        != nil
                else { return }
                offset += UInt64(count)
            }
        }
        thread.start()
    }

    /// Tells the app each new size of the surface.
    private static func follow(
        _ sizes: SurfaceSizes,
        after opened: TerminalSize,
        calls: HelperCalls
    ) -> Task<Void, Never> {
        Task {
            var told = opened
            for await size in sizes.changes where size != told {
                _ = try? await calls.call(.attachResize, AttachResizeParams(size: size))
                told = size
            }
        }
    }

    private static func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }
}

/// The helper's calls to the app and their answers.
private actor HelperCalls {
    let connection: FrameConnection
    private var nextID: Int64 = 1
    private var waiting: [RequestID: CheckedContinuation<[UInt8]?, Never>] = [:]
    private var reading: Task<Void, Never>?

    init(connection: FrameConnection) {
        self.connection = connection
    }

    func call<Params, Result>(_ method: RPCMethod<Params, Result>, _ params: Params) async throws(HostError) -> Result {
        startReading()
        let id = RequestID(rawValue: nextID)
        nextID += 1
        guard let json = try? RPCCoding.encode(RPCRequest(id: id, method: method.name, params: params)) else {
            throw .internal
        }
        let reply = await withCheckedContinuation { continuation in
            waiting[id] = continuation
            if (try? connection.sendRPC(json)) == nil { waiting.removeValue(forKey: id)?.resume(returning: nil) }
        }
        guard let reply, let success = try? RPCCoding.decode(RPCSuccess<Result>.self, from: reply) else {
            throw .refused(.notOnThisMachine)
        }
        return success.result
    }

    private func startReading() {
        guard reading == nil else { return }
        let messages = connection.rpcMessages
        reading = Task {
            for await message in messages {
                self.received(message)
            }
            self.finish()
        }
    }

    private func received(_ message: [UInt8]) {
        switch try? RPCEnvelope(json: message) {
        case .success(let id)?, .failure(.some(let id), _)?:
            waiting.removeValue(forKey: id)?.resume(returning: message)
        default:
            break
        }
    }

    private func finish() {
        for continuation in waiting.values {
            continuation.resume(returning: nil)
        }
        waiting = [:]
    }
}

/// The sizes of the helper's terminal: its size now, and a new one after each SIGWINCH.
private final class SurfaceSizes: Sendable {
    let changes: AsyncStream<TerminalSize>
    private let terminal: Int32
    private let signals: any DispatchSourceSignal

    init(of terminal: Int32) {
        self.terminal = terminal
        let (changes, continuation) = AsyncStream.makeStream(
            of: TerminalSize.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.changes = changes
        signals = DispatchSource.makeSignalSource(
            signal: SIGWINCH,
            queue: DispatchQueue(label: "dev.drakkar.attach.winch")
        )
        signal(SIGWINCH, SIG_IGN)
        signals.setEventHandler {
            if let size = Self.size(of: terminal) { continuation.yield(size) }
        }
        signals.setCancelHandler {
            continuation.finish()
        }
        signals.resume()
    }

    /// The terminal's size now; `nil` when it is no terminal.
    var current: TerminalSize? {
        Self.size(of: terminal)
    }

    func stop() {
        signals.cancel()
    }

    private static func size(of terminal: Int32) -> TerminalSize? {
        var window = winsize()
        guard ioctl(terminal, TIOCGWINSZ, &window) == 0, window.ws_col > 0, window.ws_row > 0 else { return nil }
        return TerminalSize(cols: window.ws_col, rows: window.ws_row)
    }
}

/// The terminal's settings before the helper made it raw, put back when it ends.
private struct RawMode {
    private let descriptor: Int32
    private let saved: termios

    /// Puts a terminal in raw mode: every byte goes to the session as typed, Ctrl-C included.
    ///
    /// - Returns: `nil` when `descriptor` is not a terminal.
    init?(_ descriptor: Int32) {
        var settings = termios()
        guard isatty(descriptor) == 1, tcgetattr(descriptor, &settings) == 0 else { return nil }
        self.descriptor = descriptor
        saved = settings
        cfmakeraw(&settings)
        tcsetattr(descriptor, TCSANOW, &settings)
    }

    func restore() {
        var settings = saved
        tcsetattr(descriptor, TCSANOW, &settings)
    }
}
