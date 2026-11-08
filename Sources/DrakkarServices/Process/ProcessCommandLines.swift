import Darwin
import DrakkarModel

/// Reads what a process was started with, to name the program running in a pane.
package protocol ProcessCommandLines: Sendable {
    /// The arguments `pid` was started with; `nil` when the process is gone or not the user's.
    func arguments(of pid: Int32) -> [String]?

    /// The value of the variable `name` in the environment `pid` was started with, or that it is not set
    /// or the environment cannot be read.
    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup

    /// Whether `pid` is the terminal's own shell rather than a program it started.
    ///
    /// A shell running a builtin, a loop or a function is itself in front of the terminal.
    func isSessionShell(_ pid: Int32) -> Bool
}

/// ``ProcessCommandLines`` from the kernel (`KERN_PROCARGS2`, `proc_pidinfo`): no files read.
package struct SystemProcessCommandLines: ProcessCommandLines {
    package init() {}

    package func arguments(of pid: Int32) -> [String]? {
        Self.record(of: pid).flatMap(ProcessArguments.parse)
    }

    package func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
        Self.record(of: pid).map { ProcessArguments.environmentValue(name, in: $0) } ?? .unreadable
    }

    /// The process's `KERN_PROCARGS2` record: its arguments and environment.
    private static func record(of pid: Int32) -> [UInt8]? {
        guard pid > 0, let size = argumentsMax() else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var record = [UInt8](repeating: 0, count: size)
        var length = size
        guard sysctl(&mib, UInt32(mib.count), &record, &length, nil, 0) == 0 else { return nil }
        return Array(record.prefix(length))
    }

    /// The shell leads the terminal's session, or is the child of the `login` that leads it; a
    /// program the shell started is the shell's child.
    package func isSessionShell(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        let session = getsid(pid)
        guard session > 0 else { return false }
        if session == pid { return true }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return Int32(info.pbi_ppid) == session
    }

    /// The largest argument record the kernel hands out (`KERN_ARGMAX`).
    private static func argumentsMax() -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var length = MemoryLayout<Int32>.size
        guard sysctl(&mib, UInt32(mib.count), &value, &length, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }
}
