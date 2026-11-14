import Testing

@testable import DrakkarRemote

/// What ssh and the remote programs print, read as text: the reason of a failed connection must reach the user.
@Suite("Printed text")
struct PrintedTextTests {
    @Test("UTF-8 is read as UTF-8; bytes that are not UTF-8 are read as Latin-1, not lost")
    func fallsBackToLatin1() {
        #expect(String(printed: Array("Host key for caf\u{E9} changed".utf8)) == "Host key for caf\u{E9} changed")
        // A server's message in Latin-1: as UTF-8 it is invalid, and an empty reason would tell the user nothing.
        let latin1: [UInt8] = Array("Permission denied (caf".utf8) + [0xE9] + Array(")".utf8)
        #expect(String(printed: latin1) == "Permission denied (caf\u{E9})")
        #expect(String(printed: [UInt8]()).isEmpty)
    }
}
