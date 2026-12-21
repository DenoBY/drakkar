import Darwin
import DrakkarHost
import DrakkarModel

extension DarwinPlatform {
    package var loopbackPeers: any LoopbackPeers { DarwinLoopbackPeers() }
}

/// ``LoopbackPeers`` from the kernel's file tables through libproc, the way `lsof` reads them: macOS tells the
/// process of a peer only for a Unix socket (`LOCAL_PEERPID`), not for TCP.
package struct DarwinLoopbackPeers: LoopbackPeers {
    package init() {}

    package func session(_ session: Int32, holdsConnectionFrom peerPort: UInt16, to port: UInt16) -> Bool {
        DarwinProcessTable().allPIDs().contains { pid in
            getsid(pid) == session && Self.holds(pid, from: peerPort, to: port)
        }
    }

    private static func holds(_ pid: pid_t, from peerPort: UInt16, to port: UInt16) -> Bool {
        descriptors(of: pid).contains { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                info.psi.soi_kind == Int32(SOCKINFO_TCP)
            else {
                return false
            }
            let ends = info.psi.soi_proto.pri_tcp.tcpsi_ini
            return UInt16(bigEndian: UInt16(truncatingIfNeeded: ends.insi_lport)) == peerPort
                && UInt16(bigEndian: UInt16(truncatingIfNeeded: ends.insi_fport)) == port
                && isLoopback(ends)
        }
    }

    private static func descriptors(of pid: pid_t) -> [proc_fdinfo] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Descriptors opened between the two calls are of no interest: the connection is open before the first.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride)
        let filled = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        return Array(descriptors.prefix(max(0, Int(filled)) / stride))
    }

    private static func isLoopback(_ ends: in_sockinfo) -> Bool {
        if ends.insi_vflag & UInt8(INI_IPV4) != 0 {
            return UInt32(bigEndian: ends.insi_faddr.ina_46.i46a_addr4.s_addr) >> 24 == 127
        }
        var address = ends.insi_faddr.ina_6
        let loopback = in6addr_loopback
        return withUnsafeBytes(of: &address) { mine in
            withUnsafeBytes(of: loopback) { $0.elementsEqual(mine) }
        }
    }
}
