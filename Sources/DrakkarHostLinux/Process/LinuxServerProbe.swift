import DrakkarHost
import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

extension LinuxPlatform {
    package var serverProbe: (any ServerProbe)? { LinuxServerProbe() }
}

/// ``ServerProbe`` from `/proc`: parents from each process's `stat`, arguments from `cmdline`, listening sockets from
/// `net/tcp` and `net/tcp6` by the socket inodes of `fd`, processor time from `stat`; nothing is launched. Which
/// processes run a command and what makes a server is ``ProcessTreeProbe``'s, as on macOS; the system's temporary
/// ports are `net.ipv4.ip_local_port_range`, which IPv6 sockets take theirs from too.
package struct LinuxServerProbe: ServerProbe {
    /// The `/proc` it reads; another folder of the same layout in tests.
    let root: String
    /// The user whose processes' arguments are read: another user's are no agent's commands.
    let user: UInt32

    package init(root: String = "/proc", user: UInt32 = getuid()) {
        self.root = root
        self.user = user
    }

    @concurrent
    package func activity(of commands: [String: String], under pid: Int32) async -> [String: ShellActivity] {
        guard pid > 0, !commands.isEmpty else { return [:] }
        var tree = ProcessTreeProbe(
            processes: ProcProcesses(root: root, table: ProcTable(root: root, user: user)),
            temporaryPorts: Self.temporaryPorts(root: root)
        )
        return tree.activity(of: commands, under: pid)
    }

    /// The ports the system gives a socket bound to port 0; Linux's default when they cannot be read.
    static func temporaryPorts(root: String = "/proc") -> ClosedRange<Int> {
        let text = (try? POSIX.readAll("\(root)/sys/net/ipv4/ip_local_port_range")).flatMap {
            String(validating: $0, as: UTF8.self)
        }
        let fields = text?.split(whereSeparator: \.isWhitespace).compactMap { Int($0) } ?? []
        guard fields.count == 2, 0 < fields[0], fields[0] <= fields[1], fields[1] <= 65535 else { return 32768...60999 }
        return fields[0]...fields[1]
    }

    /// The local ports of the sockets in the LISTEN state of a `net/tcp` or `net/tcp6` table, by socket inode.
    ///
    /// Each line after the header is `sl local_address rem_address st … uid timeout inode …`, the local address
    /// `<address>:<port>` and the state in hex, LISTEN `0A`.
    static func listeningPorts(inTable bytes: [UInt8]) -> [UInt64: Int] {
        var ports: [UInt64: Int] = [:]
        for line in bytes.split(separator: UInt8(ascii: "\n")).dropFirst() {
            let fields = line.split(whereSeparator: { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") })
            guard fields.count > 9, fields[3].elementsEqual("0A".utf8),
                let colon = fields[1].lastIndex(of: UInt8(ascii: ":")),
                let port = number(fields[1][(colon + 1)...], radix: 16),
                let inode = number(fields[9]).flatMap(UInt64.init(exactly:)), inode > 0
            else { continue }
            ports[inode] = port
        }
        return ports
    }

    /// The number the ASCII digits of `bytes` write in `radix`; `nil` for anything else.
    private static func number(_ bytes: ArraySlice<UInt8>, radix: Int = 10) -> Int? {
        String(validating: bytes, as: UTF8.self).flatMap { Int($0, radix: radix) }
    }

    /// The processor time of a `/proc/<pid>/stat`: user and system time of the process and of the children it waited
    /// for, the 14th to 17th fields, in clock ticks.
    ///
    /// - Returns: The time, `nil` for another layout.
    static func processorTime(ofStat bytes: [UInt8], ticksPerSecond: Int) -> Duration? {
        // The name in parentheses may hold spaces and parentheses itself: the 3rd field begins after its last `)`.
        guard ticksPerSecond > 0, let close = bytes.lastIndex(of: UInt8(ascii: ")")) else { return nil }
        let fields = bytes[(close + 1)...].split(separator: UInt8(ascii: " "))
        guard fields.count > 14 else { return nil }
        var ticks = 0
        for field in fields[11...14] {
            guard let value = number(field) else { return nil }
            ticks += value
        }
        return .seconds(ticks) / ticksPerSecond
    }
}

/// The processes as `/proc` tells them, each table read once, when first asked for.
private final class ProcProcesses: ProbedProcesses {
    let root: String
    let table: ProcTable
    private lazy var childrenByParent: [Int32: [Int32]] = {
        var children: [Int32: [Int32]] = [:]
        for pid in table.allPIDs() {
            guard let parent = ProcTable.statFields(try? POSIX.readAll("\(root)/\(pid)/stat"))?.parent else {
                continue
            }
            children[parent, default: []].append(pid)
        }
        return children
    }()
    /// The listening sockets of this network namespace, the host's own: their ports by inode.
    private lazy var listeningSockets: [UInt64: Int] = {
        var ports: [UInt64: Int] = [:]
        for table in ["tcp", "tcp6"] {
            guard let bytes = try? POSIX.readAll("\(root)/net/\(table)") else { continue }
            ports.merge(LinuxServerProbe.listeningPorts(inTable: bytes)) { first, _ in first }
        }
        return ports
    }()
    private static let ticksPerSecond = Int(sysconf(Int32(_SC_CLK_TCK)))

    init(root: String, table: ProcTable) {
        self.root = root
        self.table = table
    }

    func children(of pid: Int32) -> [Int32] {
        childrenByParent[pid] ?? []
    }

    func arguments(of pid: Int32) -> [String]? {
        table.arguments(of: pid)
    }

    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
        table.environmentValue(name, of: pid)
    }

    func listeningPorts(of pid: Int32) -> [Int] {
        // `socket:[<inode>]` for each socket the process holds; another user's descriptors cannot be read.
        let folder = "\(root)/\(pid)/fd"
        var ports: [Int] = []
        for name in POSIX.names(in: folder) {
            guard let target = POSIX.readLink("\(folder)/\(name)"), target.hasPrefix("socket:["), target.hasSuffix("]"),
                let inode = UInt64(target.dropFirst("socket:[".count).dropLast()),
                let port = listeningSockets[inode]
            else { continue }
            ports.append(port)
        }
        return ports
    }

    func processorTime(of pid: Int32) -> Duration {
        guard let bytes = try? POSIX.readAll("\(root)/\(pid)/stat") else { return .zero }
        return LinuxServerProbe.processorTime(ofStat: bytes, ticksPerSecond: Self.ticksPerSecond) ?? .zero
    }
}
