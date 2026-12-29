import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

struct ConversationFeedTests {
    private static let session = AgentSession(agent: .claude, id: "one")

    private static func answers(_ numbers: Range<Int>, bytes: Int = 10) -> [TranscriptItem] {
        numbers.map { .answer(markdown: "\($0) " + String(repeating: "x", count: bytes)) }
    }

    private static func call(_ id: String, _ state: ToolCall.State, output: String = "") -> TranscriptItem {
        .toolCall(ToolCall(id: id, name: "Bash", argument: "make", output: output, state: state))
    }

    private static func size(_ line: ConversationLine) throws -> Int { try RPCCoding.encoder.encode(line).count }

    @Test func firstLineIsTheEndAndEarlierOnesComeInOrder() throws {
        let items = Self.answers(0..<100, bytes: 200)
        var feed = ConversationFeed(mostBytes: 4000)
        var copy = ConversationCopy()
        let lines = feed.lines(to: items, of: Self.session)
        #expect(lines.count == 1)
        #expect(try Self.size(lines[0]) < 5000)
        for line in lines { laid(line, on: &copy) }
        #expect(copy.first > 0 && copy.first + copy.items.count == 100)
        while copy.first > 0 { laid(feed.earlier(), on: &copy) }
        #expect(copy.items == items.map(ConversationItem.init))
        laid(feed.earlier(), on: &copy)
        #expect(copy.items.count == 100)
    }

    @Test func onlyWhatChangedIsSent() {
        var items = Self.answers(0..<20) + [Self.call("a", .pending)] + Self.answers(20..<30)
        var feed = ConversationFeed()
        _ = feed.lines(to: items, of: Self.session)
        items[20] = Self.call("a", .succeeded, output: "ok")
        items += Self.answers(30..<31)
        #expect(
            feed.lines(to: items, of: Self.session) == [
                .changed(from: 20, items: [ConversationItem(items[20])]),
                .changed(from: 31, items: [ConversationItem(items[31])]),
            ]
        )
        #expect(feed.lines(to: items, of: Self.session).isEmpty)
    }

    @Test func changeOfAnItemTheClientDoesNotHaveIsNotSentButComesWithItsPage() {
        var items = [Self.call("a", .pending)] + Self.answers(0..<50, bytes: 200)
        var feed = ConversationFeed(mostBytes: 2000)
        var copy = ConversationCopy()
        for line in feed.lines(to: items, of: Self.session) { laid(line, on: &copy) }
        items[0] = Self.call("a", .succeeded)
        #expect(feed.lines(to: items, of: Self.session).isEmpty)
        while copy.first > 0 { laid(feed.earlier(), on: &copy) }
        #expect(copy.items.first == ConversationItem(items[0]))
    }

    @Test func rewrittenConversationAndAnotherSessionStartOver() throws {
        let items = Self.answers(0..<10)
        var feed = ConversationFeed()
        _ = feed.lines(to: items, of: Self.session)
        let compacted = [TranscriptItem.notice(text: "Conversation compacted", isError: false)] + items.suffix(9)
        let cleared = AgentSession(agent: .claude, id: "two")
        for (latest, session, revision) in [
            (compacted, Self.session, 2), (Array(compacted.prefix(3)), Self.session, 3), ([], cleared, 4),
        ] {
            let lines = feed.lines(to: latest, of: session)
            #expect(
                lines == [
                    .start(session: session, revision: revision, from: 0, items: latest.map(ConversationItem.init))
                ]
            )
        }
        #expect(throws: HostError.conflict) { try feed.item(0, of: 1) }
        #expect(throws: HostError.notFound) { try feed.item(0, of: 4) }
    }

    @Test func hugeItemIsCutAndComesWholeByItsNumber() throws {
        let huge = String(repeating: "line of output\n", count: 60_000)
        var feed = ConversationFeed()
        var copy = ConversationCopy()
        let items = Self.answers(0..<3) + [Self.call("a", .succeeded, output: huge)] + Self.answers(3..<5)
        for line in feed.lines(to: items, of: Self.session) {
            #expect(try Self.size(line) <= ConversationLine.mostBytes)
            laid(line, on: &copy)
        }
        #expect(copy.first == 0)
        #expect(copy.items.map(\.isCut) == [false, false, false, true, false, false])
        #expect(try feed.item(3, of: copy.revision) == items[3])
    }

    @Test func clientFarBehindGetsTheEndAnew() {
        var feed = ConversationFeed(mostBytes: 2000)
        _ = feed.lines(to: Self.answers(0..<5, bytes: 200), of: Self.session)
        let lines = feed.lines(to: Self.answers(0..<100, bytes: 200), of: Self.session)
        guard case .start(_, 2, let from, let items) = lines.first else {
            Issue.record("\(lines)")
            return
        }
        #expect(from + items.count == 100 && from > 5)
    }

    @Test func copyEqualsTheConversationWhateverHappensToIt() {
        var random = SeededRandom(seed: 7)
        for _ in 0..<200 {
            var feed = ConversationFeed(mostBytes: 1500)
            var copy = ConversationCopy()
            var items: [TranscriptItem] = []
            for step in 0..<40 {
                if feed.revision > 0, step.isMultiple(of: 9) { laid(feed.earlier(), on: &copy) }
                Self.change(&items, step: step, using: &random)
                for line in feed.lines(to: items, of: Self.session) { laid(line, on: &copy) }
                #expect(copy.first + copy.items.count == items.count)
                #expect(copy.items == items[copy.first...].map(ConversationItem.init))
            }
        }
    }

    private static func change(_ items: inout [TranscriptItem], step: Int, using random: inout SeededRandom) {
        switch Int.random(in: 0..<9, using: &random) {
        case 0..<3: items.append(call("\(step)", .pending))
        case 3..<5: items += answers(step..<step + 1, bytes: 100)
        case 5..<7:
            let number = items.indices.randomElement(using: &random)
            guard let number, case .toolCall(var call) = items[number] else { return }
            call.state = .succeeded
            call.output += "more"
            items[number] = .toolCall(call)
        case 7: items.removeLast(min(items.count, Int.random(in: 0..<4, using: &random)))
        default: items = Array(items.dropFirst())
        }
    }
}

private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
