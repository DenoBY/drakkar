import Darwin

/// Which processes still run: a killed process stays a zombie, which `kill(pid, 0)` still finds, until whoever
/// adopted it reaps it.
enum ProcessLiveness {
    /// Returns whether `pid` names a process that is not a zombie.
    static func runs(_ pid: pid_t) -> Bool {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbsi_status != UInt32(SZOMB)
    }

    /// Returns whether a member of the process group `group` runs.
    static func groupRuns(_ group: pid_t) -> Bool {
        guard group > 0 else { return false }
        let filter = UInt32(PROC_PGRP_ONLY)
        let estimate = proc_listpids(filter, UInt32(group), nil, 0)
        guard estimate > 0 else { return false }
        // Members that start between the two calls are left out: none starts once the group got SIGKILL.
        var members = [pid_t](repeating: 0, count: Int(estimate) / MemoryLayout<pid_t>.stride + 8)
        let bytes = members.withUnsafeMutableBytes { buffer in
            proc_listpids(filter, UInt32(group), buffer.baseAddress, Int32(buffer.count))
        }
        return members.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.stride).contains(where: runs)
    }
}
