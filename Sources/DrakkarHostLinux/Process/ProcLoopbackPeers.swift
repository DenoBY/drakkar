import DrakkarHost
import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

extension LinuxPlatform {
    package var loopbackPeers: any LoopbackPeers { ProcLoopbackPeers() }
}

/// ``LoopbackPeers`` from `/proc`: the inode of the connection's client end in `net/tcp` and `net/tcp6`, then the
/// processes of the session whose `fd` links to that socket. `SO_PEERCRED` tells the peer of a Unix socket only.
package struct ProcLoopbackPeers: LoopbackPeers {
    /// The `/proc` it reads; another folder of the same layout in tests.
    let root: String

    package init(root: String = "/proc") {
        self.root = root
    }

    package func session(_ session: Int32, holdsConnectionFrom peerPort: UInt16, to port: UInt16) -> Bool {
        let sockets = Set(
            ["net/tcp", "net/tcp6"].flatMap { table in
                Self.inodes(in: (try? POSIX.readAll("\(root)/\(table)")) ?? [], from: peerPort, to: port)
            }
            .map { "socket:[\($0)]" }
        )
        guard !sockets.isEmpty else { return false }
        let table = ProcTable(root: root)
        return table.stats().contains { pid, stat in
            stat.session == session
                && POSIX.names(in: "\(root)/\(pid)/fd").contains { name in
                    POSIX.readLink("\(root)/\(pid)/fd/\(name)").map(sockets.contains) ?? false
                }
        }
    }

    /// The inodes of the loopback sockets in a `net/tcp` table whose own end is `peerPort` and whose other end is
    /// `port`.
    static func inodes(in table: [UInt8], from peerPort: UInt16, to port: UInt16) -> [String] {
        table.split(separator: UInt8(ascii: "\n")).dropFirst().compactMap { line in
            let fields = line.split(separator: UInt8(ascii: " ")).map { String(validating: $0, as: UTF8.self) ?? "" }
            guard fields.count > 9, let own = Self.end(fields[1]), let other = Self.end(fields[2]),
                own.port == peerPort, other.port == port, Self.isLoopback(other.address)
            else {
                return nil
            }
            return fields[9]
        }
    }

    /// An `ADDRESS:PORT` of the table, both in hex.
    private static func end(_ field: String) -> (address: String, port: UInt16)? {
        let parts = field.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1], radix: 16) else { return nil }
        return (String(parts[0]), port)
    }

    /// The table writes an address as 32-bit words in the machine's order, little-endian on every server Drakkar
    /// supports: 127.0.0.1 is `0100007F`, `::1` ends with `01000000`, a v4-mapped 127.x ends with `FFFF0000` and
    /// `..7F`.
    private static func isLoopback(_ address: String) -> Bool {
        let hex = address.uppercased()
        switch hex.count {
        case 8:
            return hex.hasSuffix("7F")
        case 32:
            let words = stride(from: 0, to: 32, by: 8).map { offset in
                String(hex.dropFirst(offset).prefix(8))
            }
            guard words[0] == "00000000", words[1] == "00000000" else { return false }
            return words[2...] == ["00000000", "01000000"] || (words[2] == "FFFF0000" && words[3].hasSuffix("7F"))
        default:
            return false
        }
    }
}
