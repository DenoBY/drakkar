import DrakkarModel
import DrakkarTestSupport
import Testing

@Suite(.hangGuard)
struct TerminalCopyQueueTests {
    private var queue = TerminalCopyQueue<Int>()

    @Test("Output is joined up to the size asked for, and taking a piece makes room for more")
    mutating func output() {
        for text in ["abc", "d", "e"] { add(text) }
        #expect(queue.pieces == [.output(Array("abcd".utf8)), .output(Array("e".utf8))])
        let half = String(repeating: "x", count: TerminalCopyLimits.queuedOutput / 2)
        let fits = [add(half), add(half)]
        #expect(fits == [true, false])
        #expect(queue.pieces.count == 3)
        let taken = [queue.takeFirst(), queue.takeFirst()]
        #expect(taken == [.output(Array("abcd".utf8)), .output(Array("e".utf8))])
        let fitsNow = add(half)
        #expect(fitsNow)
    }

    @Test(
        "A snapshot owed takes the place of the queue; the screen never stands in for a scrollback still to come",
        arguments: [TerminalCopyScope.screen, .scrollback]
    )
    mutating func owed(first: TerminalCopyScope) {
        queue.add(snapshot: first, [1], 80)
        add("after")
        queue.owe(.screen)
        #expect(queue.pieces.isEmpty)
        #expect(queue.owed == first)
        queue.owe(.screen)
        #expect(queue.owed == first)
        queue.owe(.scrollback)
        #expect(queue.owed == .scrollback)
        queue.add(snapshot: .scrollback, [2], 80)
        #expect(queue.owed == nil)
        let taken = queue.takeFirst()
        #expect(taken == .snapshot(.scrollback, [2], 80))
        queue.owe(.screen)
        #expect(queue.owed == .screen)
    }

    @Test("Of sizes one after another the last is enough for a reader that asks for it so")
    mutating func sizes() {
        queue.add(80)
        queue.add(90)
        #expect(queue.pieces == [.resized(80), .resized(90)])
        queue.add(100, replacingLastSize: true)
        #expect(queue.pieces == [.resized(80), .resized(100)])
    }

    @discardableResult
    private mutating func add(_ text: String) -> Bool {
        Array(text.utf8).withUnsafeBufferPointer { queue.add(output: $0, joiningUpTo: 4) }
    }
}
