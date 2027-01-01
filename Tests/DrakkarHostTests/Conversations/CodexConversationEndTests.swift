import DrakkarModel
import DrakkarProtocol
import Testing

@testable import DrakkarHost

struct CodexConversationEndTests {
    private static let session = AgentSession(agent: .codex, id: "one")

    private static func turn(
        _ number: Int,
        _ status: String = "completed",
        completedAt: JSONValue = 5,
        durationMs: JSONValue = 1500,
        texts: [String] = ["Look", "Done"]
    ) -> JSONValue {
        [
            "id": .string("turn-\(number)"), "status": .string(status), "completedAt": completedAt,
            "durationMs": durationMs, "error": ["message": "High demand"],
            "items": .array(
                texts.enumerated().map { index, text in
                    ["type": "agentMessage", "id": .string("\(number)-\(index)"), "text": .string("\(text) \(number)")]
                }
            ),
        ]
    }

    private static let running = turn(8, "interrupted", completedAt: .null, durationMs: .null, texts: ["Look"])
    private static let eventful = [
        turn(0), turn(1, "failed"), turn(2, texts: []), turn(3, "interrupted"),
        turn(4, "interrupted", completedAt: .null, durationMs: .null), turn(5, texts: ["Look", "Look", "Done"]),
        turn(6, durationMs: .null, texts: []), turn(7), running,
    ]

    private static func turns(_ told: some Sequence<JSONValue>) -> [CodexTurn] { told.map(CodexTurn.init) }

    private static func whole(_ told: [JSONValue]) -> CodexConversation {
        var conversation = CodexConversation()
        conversation.take(whole: turns(told))
        return conversation
    }

    @Test(arguments: 1..<eventful.count)
    func wholeGoesOnFromTheEndWithoutAStart(cut: Int) {
        var conversation = CodexConversation()
        conversation.begin(withEnd: Self.turns(Self.eventful[cut...]))
        var feed = ConversationFeed()
        var copy = ConversationCopy()
        for line in feed.lines(to: conversation.reading, of: Self.session) { laid(line, on: &copy) }
        let told = copy
        #expect(copy.hasEarlier && !copy.items.isEmpty)

        conversation.take(whole: Self.turns(Self.eventful))
        #expect(conversation.reading.items == CodexTranscript.items(ofTurns: Self.eventful))
        #expect(feed.lines(to: conversation.reading, of: Self.session).isEmpty)

        let goesOn = conversation.goOn(withEnd: Self.turns([Self.eventful[7], Self.running, Self.turn(9)]))
        #expect(goesOn)
        let lines = feed.lines(to: conversation.reading, of: Self.session)
        #expect(lines.allSatisfy { if case .changed = $0 { true } else { false } })
        for line in lines { laid(line, on: &copy) }
        #expect(copy.first == told.first && copy.items.starts(with: told.items))
        while copy.hasEarlier { laid(feed.earlier(), on: &copy) }
        let grown = CodexTranscript.items(ofTurns: Self.eventful + [Self.turn(9)])
        #expect(copy.items == grown.map { ConversationItem($0) })
    }

    @Test func endReplacesWhatItTellsAnew() {
        let finished = [Self.eventful[7], Self.turn(8), Self.turn(9)]
        var grown = Self.whole(Self.eventful)
        let isGrown = grown.goOn(withEnd: Self.turns(finished))
        #expect(isGrown)
        #expect(grown == Self.whole(Self.eventful[..<7] + finished))

        let afterARevert = [Self.eventful[2], Self.eventful[3], Self.turn(10)]
        var reverted = Self.whole(Self.eventful)
        let isReverted = reverted.goOn(withEnd: Self.turns(afterARevert))
        #expect(isReverted)
        #expect(reverted == Self.whole(Self.eventful[..<2] + afterARevert))
    }

    @Test func endThatDoesNotMeetTheConversationIsNotTaken() {
        var conversation = Self.whole(Self.eventful)
        let goesOnFarAhead = conversation.goOn(withEnd: Self.turns([Self.turn(20), Self.turn(21)]))
        let goesOnWithNothing = conversation.goOn(withEnd: [])
        #expect(!goesOnFarAhead && !goesOnWithNothing)
        #expect(conversation == Self.whole(Self.eventful))
    }

    @Test func onlyATurnWithoutAnEndMayStillRun() {
        let running = Self.eventful.map { CodexTurn($0).mayStillRun }
        #expect(running == [false, false, false, false, true, false, false, false, true])
    }
}
