import Darwin
import DrakkarHost
import DrakkarModel

extension DarwinPlatform {
    package var processTable: any ProcessTable { DarwinProcessTable() }
    package var serverProbe: (any ServerProbe)? { DarwinServerProbe() }
}

/// ``ProcessTable`` from the kernel: libproc and `KERN_PROCARGS2`, no files read.
package struct DarwinProcessTable: ProcessTable {
    package init() {}

    package func snapshot() -> ProcessSnapshot {
        let uid = getuid()
        var snapshot = ProcessSnapshot()
        for pid in allPIDs() {
            var short = proc_bsdshortinfo()
            let shortSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSize) == shortSize else { continue }
            snapshot.parents[pid] = Int32(bitPattern: short.pbsi_ppid)
            // Other users' processes are not the user's work, and their paths are not readable anyway.
            guard short.pbsi_uid == uid else { continue }
            var paths = proc_vnodepathinfo()
            let pathsSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, pathsSize) == pathsSize,
                let directory = Self.cString(of: paths.pvi_cdir.vip_path), !directory.isEmpty
            else {
                continue
            }
            snapshot.processes.append(
                ProcessSnapshot.Process(
                    pid: pid,
                    name: Self.name(of: pid) ?? Self.cString(of: short.pbsi_comm) ?? "",
                    directory: directory
                )
            )
        }
        return snapshot
    }

    package func allPIDs() -> [Int32] {
        // The count grows between the two calls when processes start; spare room avoids a short list.
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else {
            return []
        }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        return Array(pids.prefix(max(0, Int(count)))).filter { $0 > 0 }
    }

    package func arguments(of pid: Int32) -> [String]? {
        Self.record(of: pid).flatMap(ProcessArguments.parse)
    }

    package func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
        Self.record(of: pid).map { ProcessArguments.environmentValue(name, in: $0) } ?? .unreadable
    }

    package func owner(of pid: Int32) -> UInt32? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbsi_uid
    }

    package func members(ofGroup group: Int32) -> Set<Int32> {
        let type = UInt32(PROC_PGRP_ONLY)
        let estimate = proc_listpids(type, UInt32(group), nil, 0)
        guard estimate > 0 else { return [] }
        // Room for processes that join between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(estimate) / MemoryLayout<pid_t>.size + 16)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(type, UInt32(group), buffer.baseAddress, Int32(buffer.count))
        }
        let count = max(0, Int(bytes) / MemoryLayout<pid_t>.size)
        return Set(pids.prefix(count).filter { $0 > 0 })
    }

    /// The shell leads the terminal's session, or is the child of the `login` that leads it; a program the shell
    /// started is the shell's child.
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

    /// The process's `KERN_PROCARGS2` record: its arguments and environment.
    private static func record(of pid: Int32) -> [UInt8]? {
        guard pid > 0, let size = argumentsMax() else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var record = [UInt8](repeating: 0, count: size)
        var length = size
        guard sysctl(&mib, UInt32(mib.count), &record, &length, nil, 0) == 0 else { return nil }
        return Array(record.prefix(length))
    }

    /// The largest argument record the kernel hands out (`KERN_ARGMAX`).
    private static func argumentsMax() -> Int? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var value: Int32 = 0
        var length = MemoryLayout<Int32>.size
        guard sysctl(&mib, UInt32(mib.count), &value, &length, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }

    private static func name(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        let length = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else {
            return nil
        }
        return String(validating: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// Decodes a fixed C character array, such as `vip_path`, up to its first zero byte.
    private static func cString<Tuple>(of tuple: Tuple) -> String? {
        withUnsafeBytes(of: tuple) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
