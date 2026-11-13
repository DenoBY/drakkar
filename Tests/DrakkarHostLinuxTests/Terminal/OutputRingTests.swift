import DrakkarProtocol
import Testing

@testable import DrakkarHostLinux

/// The ring of a session's output, by offset in all the program wrote.
struct OutputRingTests {
    func append(_ text: String, to ring: inout OutputRing) {
        Array(text.utf8).withUnsafeBufferPointer { ring.append($0) }
    }

    @Test
    func givesTheBytesFromAnOffsetItStillHolds() {
        var ring = OutputRing(capacity: 8)
        append("abcdef", to: &ring)
        #expect(ring.bytes(from: 2) == Array("cdef".utf8))
        #expect(ring.bytes(from: 6) == [])
        append("ghij", to: &ring)
        #expect(ring.start == 2)
        #expect(ring.end == 10)
        #expect(ring.bytes(from: 2) == Array("cdefghij".utf8))
        #expect(ring.bytes(from: 7) == Array("hij".utf8))
    }

    @Test
    func forgetsWhatFellOutAndWhatIsNotWrittenYet() {
        var ring = OutputRing(capacity: 8)
        append("abcdefghijkl", to: &ring)
        #expect(ring.bytes(from: 3) == nil)
        #expect(ring.bytes(from: 4) == Array("efghijkl".utf8))
        #expect(ring.bytes(from: 13) == nil)
    }

    @Test
    func takesAPieceLargerThanItself() {
        var ring = OutputRing(capacity: 4)
        append("ab", to: &ring)
        append("cdefghi", to: &ring)
        #expect(ring.end == 9)
        #expect(ring.bytes(from: 5) == Array("fghi".utf8))
        append("jk", to: &ring)
        #expect(ring.bytes(from: 7) == Array("hijk".utf8))
    }
}

/// `drakkar-host session <id> … -- <program…>`.
struct SessionCommandTests {
    @Test
    func readsTheFolderTheSizeAndTheProgram() throws {
        let command = try #require(
            SessionCommand(arguments: ["abc-1", "--cwd", "/srv/app", "--size", "120x40", "--", "bash", "-l"])
        )
        #expect(command.cwd == "/srv/app")
        #expect(command.size == TerminalSize(cols: 120, rows: 40))
        #expect(command.program == ["bash", "-l"])
        #expect(!command.detach)
        #expect(SessionCommand(arguments: command.arguments) == command)
    }

    @Test
    func refusesWhatItDoesNotTake() {
        #expect(SessionCommand(arguments: ["abc", "--"]) == nil)
        #expect(SessionCommand(arguments: ["ABC", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--cwd", "relative", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--size", "0x10", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--other", "--", "sh"]) == nil)
        #expect(SessionCommand(arguments: ["abc", "--detach", "--", "sleep", "1"])?.detach == true)
    }
}
