import Darwin
import DrakkarModel

/// ``ServerProbe`` from the kernel (`proc_listchildpids`, `KERN_PROCARGS2`, `proc_pidfdinfo`, `proc_pid_rusage`):
/// nothing is launched, no file read. Which processes run a command and what makes a server is
/// ``ProcessTreeProbe``'s; the system's temporary ports are `net.inet.ip.portrange.first`…`last`.
package struct DarwinServerProbe: ServerProbe {
    private let commandLines: any ProcessCommandLines

    package init(commandLines: any ProcessCommandLines = DarwinProcessTable()) {
        self.commandLines = commandLines
    }

    @concurrent
    package func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity] {
        guard pid > 0, !commands.isEmpty else { return [:] }
        var tree = ProcessTreeProbe(
            processes: KernelProcesses(commandLines: commandLines),
            temporaryPorts: Self.temporaryPorts()
        )
        return tree.activity(of: commands, under: pid)
    }

    /// The ports the system gives a socket bound to port 0; macOS's default when they cannot be read.
    static func temporaryPorts() -> ClosedRange<Int> {
        func read(_ name: String) -> Int? {
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
        }
        guard let first = read("net.inet.ip.portrange.first"), let last = read("net.inet.ip.portrange.last"),
            0 < first, first <= last, last <= 65535
        else { return 49152...65535 }
        return first...last
    }
}

/// The processes as libproc tells them.
private struct KernelProcesses: ProbedProcesses {
    let commandLines: any ProcessCommandLines

    func children(of pid: Int32) -> [Int32] {
        var capacity = 32
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBytes {
                proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
            }
            guard count >= 0 else { return [] }
            // A full buffer may have cut the list short.
            if Int(count) < capacity { return buffer.prefix(Int(count)).filter { $0 > 0 } }
            capacity *= 2
        }
    }

    func arguments(of pid: Int32) -> [String]? {
        commandLines.arguments(of: pid)
    }

    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
        commandLines.environmentValue(name, of: pid)
    }

    func processorTime(of pid: Int32) -> Duration {
        var usage = rusage_info_v2()
        let read = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard read == 0 else { return .zero }
        let ticks = usage.ri_user_time + usage.ri_system_time + usage.ri_child_user_time + usage.ri_child_system_time
        let nanoseconds = ticks.multipliedFullWidth(by: UInt64(Self.timebase.numer)).low / UInt64(Self.timebase.denom)
        return .nanoseconds(Int64(clamping: nanoseconds))
    }

    /// The units of the times `proc_pid_rusage` gives: Mach absolute time, not nanoseconds on Apple silicon.
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info.denom == 0 ? mach_timebase_info_data_t(numer: 1, denom: 1) : info
    }()

    func listeningPorts(of pid: Int32) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Room for descriptors opened since the size was read.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let read = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard read > 0 else { return [] }
        let infoSize = Int32(MemoryLayout<socket_fdinfo>.size)
        var ports: [Int] = []
        for descriptor in descriptors.prefix(Int(read) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, infoSize) == infoSize else {
                continue
            }
            let tcp = info.psi.soi_proto.pri_tcp
            guard info.psi.soi_kind == Int32(SOCKINFO_TCP), tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            // The port is in network byte order in the low 16 bits.
            ports.append(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))))
        }
        return ports
    }
}
