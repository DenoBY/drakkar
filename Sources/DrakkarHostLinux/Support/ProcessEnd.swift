import CDrakkarPTY

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The end of a process that is not this one's child, waited for as an event.
///
/// The kernel makes the process's pidfd readable when it ends. A machine under load lets a process end late, and a
/// wait that gave up by the clock would go on as if it had.
enum ProcessEnd {
    /// How often the wait looks at `/proc` on a kernel without pidfds (before Linux 5.3).
    static let look: Duration = .milliseconds(20)

    /// Waits until the process `pid` ended, one not reaped yet included.
    ///
    /// - Parameters:
    ///   - pid: The process.
    ///   - limit: How long to wait at most; `nil` waits for the end itself.
    /// - Returns: Whether the process ended.
    @discardableResult
    static func wait(for pid: Int32, upTo limit: Duration? = nil) async -> Bool {
        var descriptor: Int32 = -1
        switch drakkar_pidfd_open(pid, &descriptor) {
        case 0:
            let milliseconds = limit.map(Self.milliseconds) ?? -1
            let opened = descriptor
            return await BlockingThread.run { readable(opened, within: milliseconds) } ?? false
        case ESRCH:
            return true
        default:
            return await looked(for: pid, upTo: limit)
        }
    }

    /// `limit` in whole milliseconds for `poll`, rounded up: a limit under a millisecond still waits.
    private static func milliseconds(_ limit: Duration) -> Int32 {
        let (seconds, attoseconds) = limit.components
        return Int32(clamping: seconds * 1000 + attoseconds / 1_000_000_000_000_000 + 1)
    }

    /// Polls the pidfd, then closes it.
    private static func readable(_ descriptor: Int32, within milliseconds: Int32) -> Bool {
        defer { POSIX.closeDescriptor(descriptor) }
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while true {
            let count = poll(&entry, 1, milliseconds)
            if count < 0, errno == EINTR { continue }
            return count > 0
        }
    }

    private static func looked(for pid: Int32, upTo limit: Duration?) async -> Bool {
        let clock = ContinuousClock()
        let deadline = limit.map { clock.now + $0 }
        while POSIX.isRunning(pid) {
            if let deadline, clock.now >= deadline { return false }
            try? await Task.sleep(for: look)
        }
        return true
    }
}
