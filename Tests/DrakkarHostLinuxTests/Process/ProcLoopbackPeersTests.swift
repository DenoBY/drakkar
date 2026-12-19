import Glibc
import Testing

@testable import DrakkarHostLinux

/// Which session holds the client end of a loopback connection, read from `/proc`.
struct ProcLoopbackPeersTests {
    @Test("The table gives the inode of a loopback client end only, in v4, v6 and v4-mapped form")
    func inodesOfLoopbackClientEnds() {
        let table = """
              sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
               0: 0100007F:D431 0100007F:1F90 01 00000000:00000000 00:00000000 00000000  1000        0 111 1
               1: 0100007F:1F90 0100007F:D431 01 00000000:00000000 00:00000000 00000000  1000        0 222 1
               2: 0A00000A:D431 0A00000A:1F90 01 00000000:00000000 00:00000000 00000000  1000        0 333 1
               3: 00000000000000000000000001000000:D432 00000000000000000000000001000000:1F90 01 0:0 0:0 0 1000 0 444 1
               4: 0000000000000000FFFF00000100007F:D433 0000000000000000FFFF00000100007F:1F90 01 0:0 0:0 0 1000 0 555 1
            """
        let bytes = Array(table.utf8)
        #expect(ProcLoopbackPeers.inodes(in: bytes, from: 0xD431, to: 0x1F90) == ["111"])
        #expect(ProcLoopbackPeers.inodes(in: bytes, from: 0xD432, to: 0x1F90) == ["444"])
        #expect(ProcLoopbackPeers.inodes(in: bytes, from: 0xD433, to: 0x1F90) == ["555"])
        #expect(ProcLoopbackPeers.inodes(in: bytes, from: 0x1F90, to: 0xD431) == ["222"])
        #expect(ProcLoopbackPeers.inodes(in: bytes, from: 0xD431, to: 0x1F91).isEmpty)
    }

    @Test("A connection of this process is its session's, not another session's")
    func connectionOfThisSession() throws {
        let server = try Self.socket()
        defer { close(server) }
        var address = Self.loopback(port: 0)
        try #require(Self.with(&address) { bind(server, $0, $1) } == 0)
        try #require(listen(server, 1) == 0)
        let port = try Self.port(of: server)
        let client = try Self.socket()
        defer { close(client) }
        var target = Self.loopback(port: port)
        try #require(Self.with(&target) { connect(client, $0, $1) } == 0)
        let peerPort = try Self.port(of: client)

        let peers = ProcLoopbackPeers()
        #expect(peers.session(getsid(0), holdsConnectionFrom: peerPort, to: port))
        #expect(!peers.session(getsid(0) + 1, holdsConnectionFrom: peerPort, to: port))
        #expect(!peers.session(getsid(0), holdsConnectionFrom: port, to: peerPort))
    }

    private static func socket() throws -> Int32 {
        let descriptor = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        try #require(descriptor >= 0)
        return descriptor
    }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        return address
    }

    private static func with(
        _ address: inout sockaddr_in,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32 {
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    private static func port(of descriptor: Int32) throws -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        try #require(read == 0)
        return UInt16(bigEndian: address.sin_port)
    }
}
