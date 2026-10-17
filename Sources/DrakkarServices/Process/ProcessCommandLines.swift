import Darwin
import DrakkarCore

/// Reads what a process was started with, to name the program running in a pane.
package protocol ProcessCommandLines: Sendable {
    /// The arguments `pid` was started with; `nil` when the process is gone or not the user's.
    func arguments(of pid: Int32) -> [String]?
}

/// ``ProcessCommandLines`` from the kernel (`KERN_PROCARGS2`): one `sysctl`, no files read.
package struct SystemProcessCommandLines: ProcessCommandLines {
    package init() {}

    package func arguments(of pid: Int32) -> [String]? {
        guard pid > 0, let size = Self.argumentsMax() else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var record = [UInt8](repeating: 0, count: size)
        var length = size
        guard sysctl(&mib, UInt32(mib.count), &record, &length, nil, 0) == 0 else { return nil }
        return ProcessArguments.parse(Array(record.prefix(length)))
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
