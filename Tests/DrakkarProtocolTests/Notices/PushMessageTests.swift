import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct PushMessageTests {
    private static let limit = 2752

    private func message(_ change: (inout PushNews) -> Void) -> PushMessage {
        var news = PushNews(key: "ask:1", kind: .ask, place: "shop", agent: .claude, headline: "Claude has a question")
        change(&news)
        return PushMessage(host: HostID(rawValue: "mac"), at: Timestamp(rawValue: 1), .news(news))
    }

    private func read(_ json: [UInt8]) throws -> PushNews {
        #expect(String(validating: json, as: UTF8.self) != nil)
        guard case .news(let news) = try JSONDecoder().decode(PushMessage.self, from: Data(json)).content else {
            throw CocoaError(.coderReadCorrupt)
        }
        return news
    }

    @Test(arguments: [
        "a", "ж", "\n", "\"", "\u{1}", "👩‍👩‍👧‍👦", "é", "e\u{301}", "\r\n",
        "n" + String(repeating: "\u{301}", count: 5000),
    ])
    func aLongDetailIsCutToFit(piece: String) throws {
        let whole = String(repeating: piece, count: 100_000 / piece.utf8.count + 1)
        let json = try #require(
            message { ($0.detail, $0.purpose) = (whole, "Why it is run") }.json(within: Self.limit)
        )
        #expect(json.count <= Self.limit)
        let news = try read(json)
        #expect(!news.isWhole)
        #expect(news.purpose == "Why it is run")
        #expect(whole.utf8.starts(with: (news.detail ?? "").utf8))
        let left = (news.detail ?? "").count
        #expect(whole.prefix(left) == news.detail ?? "")
    }

    @Test func theCutLeavesAsMuchAsFits() throws {
        let json = try #require(
            message { $0.detail = String(repeating: "x", count: 100_000) }.json(within: Self.limit)
        )
        #expect(json.count == Self.limit)
    }

    @Test func theDetailGoesBeforeThePurpose() throws {
        let long = String(repeating: "ю", count: 4000)
        let json = try #require(message { ($0.detail, $0.purpose) = (long, long) }.json(within: Self.limit))
        #expect(json.count <= Self.limit)
        let news = try read(json)
        #expect(news.detail == nil && !news.isWhole)
        #expect(news.purpose.map { !$0.isEmpty && long.hasPrefix($0) } == true)
    }

    @Test func theLongestNamesLeaveTheWholeOfACommandThatMayBeAllowed() throws {
        let name = PlainLine(String(repeating: "語", count: 300)).text
        let command = String(repeating: "\"", count: 480)
        let json = try #require(
            message {
                ($0.place, $0.project, $0.detail) = (name, name, command)
                $0.purpose = String(repeating: "ю", count: 200)
            }
            .json(within: Self.limit)
        )
        let news = try read(json)
        #expect(news.isWhole && news.detail == command && news.place == name && news.project == name)
    }

    private static let marked = "**bold** _it_ `rm` [x](https://a.b/c)\n\n\n# head"

    @Test func whatMayBeAllowedIsNeverRewritten() {
        for subject in [PushNews.Ask.Subject.command, .text, .edits, .plan, .questions, .init(rawValue: "new")] {
            var news = PushNews(key: "ask:1", kind: .ask, purpose: Self.marked, detail: Self.marked, lines: 4)
            news.ask = PushNews.Ask(id: UUID(), offers: [.allow, .deny], subject: subject)
            #expect(news.inPlainText == news)
        }
        for subject in [PushNews.Ask.Subject.command, .text, .edits] {
            var news = PushNews(key: "ask:1", kind: .ask, detail: Self.marked)
            news.ask = PushNews.Ask(id: UUID(), offers: [.deny], subject: subject)
            #expect(news.inPlainText == news)
        }
        let needsYou = PushNews(key: "agent:1", kind: .needsYou, detail: Self.marked)
        #expect(needsYou.inPlainText == needsYou)
    }

    @Test func whatTheAgentSaidIsPlainOnce() {
        for kind in [PushNews.Kind.done, .failed, .limit, .automation] {
            let news = PushNews(key: "agent:1", kind: kind, detail: "Ran `__init__`\n\n\n**now**", lines: 4).inPlainText
            #expect(news.detail == "Ran __init__\n\nnow" && news.lines == 3 && news.isPlain == true)
            #expect(news.inPlainText == news)
        }
        for subject in [PushNews.Ask.Subject.plan, .questions] {
            var news = PushNews(key: "ask:1", kind: .ask, detail: "## Plan\n1. **Look**", lines: 40)
            news.ask = PushNews.Ask(id: UUID(), offers: [.startPlan, .replies], subject: subject)
            #expect(news.inPlainText.detail == "Plan\n1. Look" && news.inPlainText.lines == 40)
        }
    }

    @Test func whatFitsStaysWhole() throws {
        let json = try #require(message { $0.detail = "npm test" }.json(within: Self.limit))
        let news = try read(json)
        #expect(news.isWhole && news.detail == "npm test")
    }

    @Test func whatCannotBeCutIsNotWritten() {
        let keys = (0..<200).map { "agent:\($0)-\(String(repeating: "k", count: 40))" }
        let over = PushMessage(host: HostID(rawValue: "mac"), at: Timestamp(rawValue: 1), .over(keys))
        #expect(over.json(within: Self.limit) == nil)
        #expect(message { $0.key = String(repeating: "k", count: 3000) }.json(within: Self.limit) == nil)
    }

    @Test func aMessageOfANewerHostIsRead() throws {
        let text = """
            {"v":1,"host":"h","at":5,"key":"k","kind":"dream","agent":"nobody","to":{"moon":1},"later":[1],
            "ask":{"id":"0E0F1011-1213-4415-9617-18191A1B1C1D","offers":["nap"],"subject":"sleep","x":1}}
            """
        let news = try read(Array(text.utf8))
        #expect(news.kind.rawValue == "dream" && news.agent == nil && news.target == nil && !news.isWhole)
        #expect(news.ask?.offers.map(\.rawValue) == ["nap"] && news.ask?.subject.rawValue == "sleep")
        let other = text.replacing(#""v":1"#, with: #""v":2"#)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PushMessage.self, from: Data(other.utf8))
        }
    }

    @Test func theCallsCarryTheirParamsPlainly() throws {
        let settings = PushSettings(needsMe: true, done: false, automation: true, onlyAway: false)
        let told = try JSONValue(encoding: settings)
        #expect(told == .object(["needsMe": true, "done": false, "automation": true, "onlyAway": false]))
        #expect(try JSONValue(encoding: UserSeenParams(.seconds(2))) == .object(["msAgo": 2000]))
        #expect(UserSeenParams(.seconds(-1)).ago == .zero)
        #expect(Capability.ofHost.contains(.push))
    }
}
