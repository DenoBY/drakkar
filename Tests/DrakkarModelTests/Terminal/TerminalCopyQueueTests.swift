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

    @Test("A snapshot asked for goes after what is queued, and only one of as much answers")
    mutating func owed() {
        add("before")
        queue.owe(.tail(rows: 9))
        queue.owe(.screen)
        #expect(queue.owed == .tail(rows: 9) && !queue.awaitsSnapshot)
        queue.add(snapshot: .tail(rows: 8), [1], 80)
        #expect(queue.owed == .tail(rows: 9))
        queue.add(snapshot: .scrollback, [2], 80)
        #expect(queue.owed == nil)
        #expect(
            queue.pieces == [
                .output(Array("before".utf8)), .snapshot(.tail(rows: 8), [1], 80), .snapshot(.scrollback, [2], 80),
            ]
        )
    }

    @Test(
        "A reader behind loses the queue; the screen never stands in for a scrollback still to come",
        arguments: [TerminalCopyScope.screen, .tail(rows: 9), .scrollback]
    )
    mutating func behind(first: TerminalCopyScope) {
        queue.add(snapshot: first, [1], 80)
        add("after")
        queue.fallBehind()
        #expect(queue.pieces == [.gap])
        #expect(queue.owed == first && queue.awaitsSnapshot)
        queue.add(snapshot: .screen, [2], 80)
        #expect(queue.owed == (first == .screen ? nil : first) && !queue.awaitsSnapshot)
        let half = String(repeating: "x", count: TerminalCopyLimits.queuedOutput / 2)
        let fits = [add(half), add(half), add("x")]
        #expect(fits == [true, true, false])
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
