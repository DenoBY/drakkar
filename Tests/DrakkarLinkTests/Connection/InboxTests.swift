import DrakkarTestSupport
import Testing

@testable import DrakkarLink

@Suite(.hangGuard)
struct InboxTests {
    private static let room = 4 * InboxLimit.ofEveryElement

    private func rest(of inbox: Inbox<Int>) async -> [Int] {
        var elements: [Int] = []
        for await element in inbox.elements { elements.append(element) }
        return elements
    }

    @Test func whatFitsComesInOrder() async {
        let inbox = Inbox<Int>(mostBytes: Self.room)
        for element in 0..<4 { #expect(inbox.put(element, byteCount: 0)) }
        inbox.finish()
        #expect(inbox.put(4, byteCount: 0))
        #expect(await rest(of: inbox) == [0, 1, 2, 3])
    }

    @Test(arguments: [nil, -1])
    func whatDoesNotFitDropsAllAndEnds(last: Int?) async {
        for (count, byteCount) in [(4, 0), (1, Self.room - InboxLimit.ofEveryElement)] {
            let inbox = Inbox<Int>(mostBytes: Self.room, last: last)
            for element in 0..<count { #expect(inbox.put(element, byteCount: byteCount)) }
            #expect(!inbox.put(count, byteCount: 0))
            #expect(inbox.put(count, byteCount: 0))
            #expect(await rest(of: inbox) == [last].compactMap(\.self))
        }
    }

    @Test func takenElementsMakeRoom() async {
        let inbox = Inbox<Int>(mostBytes: Self.room)
        var reader = inbox.elements.makeAsyncIterator()
        for element in 0..<100 {
            #expect(inbox.put(element, byteCount: 0) && inbox.put(-element, byteCount: 0))
            #expect(await reader.next() == element)
            #expect(await reader.next() == -element)
        }
    }

    @Test func readerThatCameFirstGetsTheElementAndTheEnd() async {
        let inbox = Inbox<Int>(mostBytes: Self.room)
        let reading = Task { await rest(of: inbox) }
        #expect(inbox.put(1, byteCount: 0))
        inbox.finish()
        #expect(await reading.value == [1])
    }

    @Test func cancelledReaderIsLetGoAndNothingIsKeptForIt() async {
        let inbox = Inbox<Int>(mostBytes: 0)
        let reading = Task { await rest(of: inbox) }
        reading.cancel()
        #expect(await reading.value.isEmpty)
        #expect(inbox.put(1, byteCount: 0))
    }
}
