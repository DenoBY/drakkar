import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

struct SignalsTests {
    /// The signals `/proc/self/status` lists on the line of `name`, `SigIgn` or `SigCgt`, as a mask.
    private static func mask(_ name: String) throws -> UInt64 {
        let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        let line = try #require(status.split(separator: "\n").first { $0.hasPrefix(name + ":") })
        return try #require(UInt64(line.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces), radix: 16))
    }

    @Test("A write to a pipe nobody reads fails with EPIPE, and SIGPIPE is caught, not ignored, so exec resets it")
    func aClosedPipeEndsTheWriteNotTheProcess() throws {
        Signals.outliveClosedPipes()
        let bit = UInt64(1) << (SIGPIPE - 1)
        #expect(try Self.mask("SigCgt") & bit != 0)
        #expect(try Self.mask("SigIgn") & bit == 0)

        var ends: [Int32] = [-1, -1]
        try #require(pipe(&ends) == 0)
        close(ends[0])
        defer { close(ends[1]) }
        var byte: UInt8 = 1
        let written = write(ends[1], &byte, 1)
        let error = errno
        #expect(written == -1)
        #expect(error == EPIPE)
    }
}
