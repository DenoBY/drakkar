import Darwin
import Foundation

/// What the processes of a background command do at one moment.
package struct ShellActivity: Sendable, Hashable {
    /// True when its process, or a process it started, listens on a TCP port of its own, outside the system's
    /// range for temporary ports.
    package var listens: Bool
    /// The processor time its processes have used, with that of the processes they waited for.
    package var processorTime: Duration

    package init(listens: Bool, processorTime: Duration = .zero) {
        self.listens = listens
        self.processorTime = processorTime
    }
}

/// Tells what the background commands of an agent do, so the agent does not wait for a server: one never
/// ends on its own.
package protocol ServerProbe: Sendable {
    /// Reads what the commands of `commands` do under process `pid`.
    ///
    /// - Parameters:
    ///   - commands: Shell commands the agent runs in the background, by task id.
    ///   - pid: The agent's process, which started them.
    /// - Returns: What the processes of each command do, by task id; a command with no process under `pid`
    ///   is left out.
    func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity]
}

/// ``ServerProbe`` from the kernel (`proc_listchildpids`, `KERN_PROCARGS2`, `proc_pidfdinfo`,
/// `proc_pid_rusage`): nothing is launched, no file read.
///
/// A command runs in a topmost process under the agent's whose arguments hold its words in order. The
/// agent starts it in a shell whose `-c` script quotes it (Claude Code runs
/// `zsh -c "… eval '<command>' < /dev/null …"`), so arguments and command are compared without quotes
/// and backslashes, word by word. A process goes to one command: the longest commands take theirs first,
/// and of the processes that hold a command, the one with the fewest other words takes it, so `npm test`
/// does not take the shell of `npm test && npm run dev`.
///
/// A server listens on the port it was told (`npm run dev` on 5173, `php artisan serve` on 8000); tests and
/// builds that serve for a while bind port 0, and the system gives them one of its temporary ports. So only
/// a listening socket outside that range (`net.inet.ip.portrange.first`…`last`) makes a server.
package struct SystemServerProbe: ServerProbe {
    private let commandLines: any ProcessCommandLines

    package init(commandLines: any ProcessCommandLines = SystemProcessCommandLines()) {
        self.commandLines = commandLines
    }

    @concurrent
    package func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity] {
        guard pid > 0, !commands.isEmpty else { return [:] }
        var tree = ProcessTree(commandLines: commandLines, temporaryPorts: Self.temporaryPorts())
        var claimed: Set<Int32> = []
        var found: [String: ShellActivity] = [:]
        let wanted = commands.map { (id: $0.key, words: Self.words($0.value)) }.filter { !$0.words.isEmpty }
        // Longest first; by id among equals, so two tasks of one command take its processes the same way
        // every time.
        for (id, words) in wanted.sorted(by: { ($0.words.count, $1.id) > ($1.words.count, $0.id) }) {
            let runners = tree.runners(of: words, under: pid, skipping: claimed)
            guard let runner = runners.min(by: { tree.arguments(of: $0).count < tree.arguments(of: $1).count })
            else { continue }
            claimed.insert(runner)
            found[id] = ShellActivity(
                listens: tree.listens(under: runner),
                processorTime: tree.processorTime(under: runner)
            )
        }
        return found
    }

    /// `text` as the words compared, with a space before and after each: no quotes or backslashes, one
    /// space between words, composed characters.
    static func words(_ text: String) -> String {
        let bare = text.precomposedStringWithCanonicalMapping.filter { !"'\"\\".contains($0) }
        let words = bare.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? "" : " " + words.joined(separator: " ") + " "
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

/// The processes under one process, read from the kernel as they are asked for.
private struct ProcessTree {
    let commandLines: any ProcessCommandLines
    /// Ports of sockets that serve for a while, not a server's.
    let temporaryPorts: ClosedRange<Int>
    private var children: [Int32: [Int32]] = [:]
    private var words: [Int32: String] = [:]
    private var listening: [Int32: Bool] = [:]

    init(commandLines: any ProcessCommandLines, temporaryPorts: ClosedRange<Int>) {
        self.commandLines = commandLines
        self.temporaryPorts = temporaryPorts
    }

    /// The topmost processes under `root` whose arguments hold `command`, both as
    /// ``SystemServerProbe/words(_:)``; `claimed`, processes other commands took, and what runs under them
    /// are left out.
    mutating func runners(of command: String, under root: Int32, skipping claimed: Set<Int32>) -> [Int32] {
        var found: [Int32] = []
        var queue = children(of: root)
        var seen = Set(queue)
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            if claimed.contains(pid) { continue }
            if arguments(of: pid).contains(command) {
                found.append(pid)
                continue
            }
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return found
    }

    /// True when `root` or a process under it listens on a TCP port outside ``temporaryPorts``.
    mutating func listens(under root: Int32) -> Bool {
        var queue = [root]
        var seen: Set<Int32> = [root]
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            if listens(pid) { return true }
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return false
    }

    /// The processor time `root` and the processes under it have used, with that of the processes they
    /// waited for: it only grows while they run.
    mutating func processorTime(under root: Int32) -> Duration {
        var queue = [root]
        var seen: Set<Int32> = [root]
        var total = Duration.zero
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            total += Self.processorTime(of: pid)
            for child in children(of: pid) where seen.insert(child).inserted { queue.append(child) }
        }
        return total
    }

    private mutating func children(of pid: Int32) -> [Int32] {
        if let known = children[pid] { return known }
        let read = Self.readChildren(of: pid)
        children[pid] = read
        return read
    }

    /// The arguments of `pid` as ``SystemServerProbe/words(_:)``; empty when they cannot be read.
    mutating func arguments(of pid: Int32) -> String {
        if let known = words[pid] { return known }
        let read = commandLines.arguments(of: pid).map { SystemServerProbe.words($0.joined(separator: " ")) } ?? ""
        words[pid] = read
        return read
    }

    private mutating func listens(_ pid: Int32) -> Bool {
        if let known = listening[pid] { return known }
        let read = Self.listeningPorts(of: pid).contains { !temporaryPorts.contains($0) }
        listening[pid] = read
        return read
    }

    private static func readChildren(of pid: Int32) -> [Int32] {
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

    /// The processor time of `pid` and of the children it waited for; zero when it cannot be read.
    private static func processorTime(of pid: Int32) -> Duration {
        var usage = rusage_info_v2()
        let read = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard read == 0 else { return .zero }
        let ticks = usage.ri_user_time + usage.ri_system_time + usage.ri_child_user_time + usage.ri_child_system_time
        let nanoseconds = ticks.multipliedFullWidth(by: UInt64(timebase.numer)).low / UInt64(timebase.denom)
        return .nanoseconds(Int64(clamping: nanoseconds))
    }

    /// The units of the times `proc_pid_rusage` gives: Mach absolute time, not nanoseconds on Apple silicon.
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info.denom == 0 ? mach_timebase_info_data_t(numer: 1, denom: 1) : info
    }()

    /// The local ports of the TCP sockets of `pid` in the LISTEN state.
    private static func listeningPorts(of pid: Int32) -> [Int] {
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
