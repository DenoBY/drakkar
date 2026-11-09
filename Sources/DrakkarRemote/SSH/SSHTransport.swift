import DrakkarProtocol

/// The protocol's transport over one ssh channel: the remote command's stdin and stdout.
///
/// stdout carries frames only (the remote command logs to stderr), so the bytes go to the
/// connection as they come. Writing has its own queue and never holds up reading.
package final class SSHTransport: HostTransport {
    package let incoming: AsyncStream<[UInt8]>
    let process: SSHProcess
    private let closed = Shared(false)

    init(process: SSHProcess) {
        self.process = process
        incoming = process.output
    }

    /// Whether this side closed the channel while it was open: the protocol gave up on it.
    var closedHere: Bool {
        closed.withLock { $0 }
    }

    package func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        try await process.write(bytes)
    }

    /// Closes stdin after what was sent, so the remote command sees the end, then stops ssh if it
    /// does not exit on its own.
    package func close() async {
        let running = !process.hasExited && !process.hasClosedOutput
        closed.withLock { $0 = running }
        await process.closeInput()
        if await process.status(waitingUpTo: .seconds(2)) == nil {
            process.terminate()
        }
    }
}
