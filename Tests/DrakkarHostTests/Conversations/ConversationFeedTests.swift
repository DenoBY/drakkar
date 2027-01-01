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
        #expect(copy.items == items.map { ConversationItem($0) })
        laid(feed.earlier(), on: &copy)
        #expect(copy.items.count == 100)
    }

    @Test func onlyWhatChangedIsSent() {
        var items = Self.answers(0..<20) + [Self.call("a", .pending)] + Self.answers(20..<30)
        var feed = ConversationFeed()
        _ = feed.lines(to: items, of: Self.session)
        items[20] = Self.call("a", .succeeded, output: "ok")
        items += Self.answers(30..<31)
        let changes = feed.lines(to: items, of: Self.session).compactMap { line in
            if case .changed(let change) = line { change } else { nil }
        }
        #expect(changes.map(\.from) == [20, 31])
        #expect(changes.map(\.items) == [[ConversationItem(items[20])], [ConversationItem(items[31])]])
        #expect(changes.map(\.revision) == [feed.revision, feed.revision])
        #expect(changes.last?.count == 32)
        #expect(feed.lines(to: items, of: Self.session).isEmpty)
    }

    @Test func callsAtOnceDoNotStartTheConversationOver() {
        let before = Self.answers(0..<100, bytes: 200)
        let calls = ["a", "b", "c"].map { Self.call($0, .pending) }
        let done = ["a", "b", "c"].map { Self.call($0, .succeeded) }
        var feed = ConversationFeed(mostBytes: 4000)
        var copy = ConversationCopy()
        for line in feed.lines(to: before + calls, of: Self.session) { laid(line, on: &copy) }
        laid(feed.earlier(), on: &copy)
        let (first, revision) = (copy.first, copy.revision)
        for latest in [before + done.prefix(1), before + done.prefix(2), before + done] {
            for line in feed.lines(to: latest, of: Self.session) {
                if case .start = line { Issue.record("Started over") }
                laid(line, on: &copy)
            }
            #expect(copy.first == first)
            #expect(copy.items == latest[first...].map { ConversationItem($0) })
        }
        #expect(copy.revision > revision)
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

    @Test func rewrittenBeforeWhatTheClientHasAndAnotherSessionStartOver() throws {
        let items = Self.answers(0..<100, bytes: 200)
        var feed = ConversationFeed(mostBytes: 4000)
        _ = feed.lines(to: items, of: Self.session)
        let revision = feed.revision
        let compacted = [TranscriptItem.notice(text: "Conversation compacted", isError: false)] + items.dropFirst(2)
        let cleared = AgentSession(agent: .claude, id: "two")
        for (latest, session) in [(compacted, Self.session), (Array(items.prefix(3)), Self.session), ([], cleared)] {
            let lines = feed.lines(to: latest, of: session)
            guard case .start(let start) = lines.first, lines.count == 1 else {
                Issue.record("\(lines)")
                return
            }
            #expect(start.session == session && start.from + start.items.count == latest.count)
        }
        #expect(throws: HostError.conflict) { try feed.item(0, of: revision) }
        #expect(throws: HostError.notFound) { try feed.item(0, of: feed.revision) }
    }

    @Test func itemThatMayHaveAnothersNumberIsNotGiven() throws {
        var feed = ConversationFeed()
        _ = feed.lines(to: Self.answers(0..<5), of: Self.session)
        let revision = feed.revision
        _ = feed.lines(to: Self.answers(0..<6), of: Self.session)
        #expect(try feed.item(4, of: revision).item == Self.answers(4..<5)[0])
        _ = feed.lines(to: Self.answers(0..<4) + Self.answers(7..<9), of: Self.session)
        #expect(throws: HostError.conflict) { try feed.item(4, of: revision) }
    }

    @Test func hugeItemIsCutAndComesWholeByItsNumber() throws {
        let huge = String(repeating: "line of output\n", count: 10_000)
        var feed = ConversationFeed()
        var copy = ConversationCopy()
        let items = Self.answers(0..<3) + [Self.call("a", .succeeded, output: huge)] + Self.answers(3..<5)
        for line in feed.lines(to: items, of: Self.session) {
            #expect(try Self.size(line) <= ConversationLine.mostBytes)
            laid(line, on: &copy)
        }
        #expect(copy.first == 0)
        #expect(copy.items.map(\.isCut) == [false, false, false, true, false, false])
        let whole = try feed.item(3, of: copy.revision)
        #expect(whole.item == items[3] && !whole.isCut)
    }

    @Test func clientFarBehindGetsTheEndAnew() {
        var feed = ConversationFeed(mostBytes: 2000)
        _ = feed.lines(to: Self.answers(0..<5, bytes: 200), of: Self.session)
        let lines = feed.lines(to: Self.answers(0..<100, bytes: 200), of: Self.session)
        guard case .start(let start) = lines.first else {
            Issue.record("\(lines)")
            return
        }
        #expect(start.from + start.items.count == 100 && start.from > 5)
    }

    @Test func copyEqualsTheConversationWhateverHappensToIt() {
        var random = SeededRandom(seed: 7)
        for _ in 0..<200 {
            var feed = ConversationFeed(mostBytes: 1500)
            var copy = ConversationCopy()
            var items: [TranscriptItem] = []
            for step in 0..<40 {
                if feed.hasBegun, step.isMultiple(of: 9) { laid(feed.earlier(), on: &copy) }
                Self.change(&items, step: step, using: &random)
                for line in feed.lines(to: items, of: Self.session) { laid(line, on: &copy) }
                #expect(copy.first + copy.items.count == items.count)
                #expect(copy.items == items[copy.first...].map { ConversationItem($0) })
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
