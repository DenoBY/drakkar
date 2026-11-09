import CDrakkarPTY
import DrakkarProtocol

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The controlling end of a pseudo-terminal a session's program runs on.
struct PseudoTerminal: Sendable {
    /// The controlling end, close-on-exec.
    let controller: Int32
    /// The path of the program's end, which the program opens as its controlling terminal.
    let terminal: String

    /// Opens a new pseudo-terminal of `size`.
    ///
    /// - Throws: `SystemError` when the system has none to give.
    static func open(size: TerminalSize) throws(SystemError) -> PseudoTerminal {
        var controller: Int32 = -1
        var name = [CChar](repeating: 0, count: 128)
        let status = drakkar_pty_open(size.cols, size.rows, &controller, &name, name.count)
        guard status == 0 else { throw SystemError("posix_openpt", path: nil, code: status) }
        let path = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return PseudoTerminal(controller: controller, terminal: String(validating: path, as: UTF8.self) ?? "")
    }

    /// Gives the terminal a new size: its foreground process group gets SIGWINCH.
    func resize(_ size: TerminalSize) {
        _ = drakkar_pty_resize(controller, size.cols, size.rows)
    }

    /// Reads what the program wrote, blocking for at most `wait`; `closed` once every holder of the program's
    /// end closed it (the read fails with EIO).
    func readBlocking(waitingAtMost wait: Duration) -> POSIX.Read {
        POSIX.readAvailable(controller, waitingAtMost: wait)
    }

    /// The process group in front of the terminal, `nil` when it has none, such as once its program ended.
    var foregroundGroup: pid_t? {
        let group = tcgetpgrp(controller)
        return group > 0 ? group : nil
    }

    /// Writes the program's input, blocking while the terminal's buffer is full.
    func writeBlocking(_ bytes: [UInt8]) {
        POSIX.writeAll(controller, bytes)
    }

    func close() {
        POSIX.closeDescriptor(controller)
    }
}
