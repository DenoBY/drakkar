import Foundation
import Testing

@testable import DrakkarServices

@Suite("Command output tail")
struct CommandOutputTailTests {
    private func lines(_ range: ClosedRange<Int>) -> Data {
        Data(range.map { "line \($0)\n" }.joined().utf8)
    }

    @Test("Short output is kept whole")
    func short() {
        var tail = CommandOutputTail()
        tail.append(Data("one\ntwo".utf8))
        tail.append(Data(" halves\n".utf8))
        #expect(tail.kept == Data("one\ntwo halves\n".utf8))
    }

    @Test("Only the last lines stay, however many came in however many chunks")
    func lastLines() {
        var tail = CommandOutputTail()
        for start in stride(from: 1, through: 9_901, by: 100) {
            tail.append(lines(start...(start + 99)))
        }
        #expect(tail.kept == lines((10_000 - CommandOutputTail.lines + 1)...10_000))
    }

    @Test("A long line is cut to the byte limit, on a whole line when one starts soon after the cut")
    func byteLimit() {
        var tail = CommandOutputTail()
        let long = Data(repeating: UInt8(ascii: "x"), count: CommandOutputTail.bytes * 3)
        tail.append(long)
        #expect(tail.kept.count == CommandOutputTail.bytes)

        tail.append(Data("\nready\n".utf8))
        tail.append(Data(repeating: UInt8(ascii: "y"), count: CommandOutputTail.bytes - 10))
        let kept = tail.kept
        #expect(kept.count <= CommandOutputTail.bytes)
        #expect(kept.starts(with: Data("ready\n".utf8)))
    }
}
