import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ConversationEndTests {
    private static let session = AgentSession(agent: .claude, id: "one")

    private static let eventful: [Data] = {
        var talk = Talk()
        talk.prompt("Build the shop")
        talk.call("early", "Agent", #"{"description":"Look around"}"#)
        talk.result("early", #"{"isAsync":true,"agentId":"ag0"}"#)
        talk.answer("Started")
        for round in 0..<3 {
            talk.task(round)
            talk.answer("Task \(round) is made")
            talk.atOnce(["a\(round)", "b\(round)", "c\(round)"])
            talk.call("bg\(round)", "Agent", #"{"description":"Find bug \#(round)"}"#)
            talk.result("bg\(round)", #"{"isAsync":true,"agentId":"ag\#(round + 1)"}"#)
            let fork = talk.last
            talk.prompt("A prompt that was edited")
            talk.answer("An answer nobody sees")
            talk.last = fork
            talk.prompt("Go on \(round)")
            talk.call("run\(round)", "Bash", #"{"command":"make"}"#)
            talk.result("run\(round)", "{}")
            if round == 1 { talk.compaction() }
            talk.handback(from: "ag\(round)")
            talk.answer("The bug is found")
            talk.report(of: round == 0 ? "early" : "bg\(round - 1)")
            talk.result("lost\(round)", "{}")
            talk.answer("Round \(round) is over")
        }
        return talk.lines
    }()

    private static func parser(of lines: ArraySlice<Data>, from start: TranscriptParser.Start) -> TranscriptParser {
        var parser = TranscriptParser(from: start)
        for line in lines { parser.consume(line: line) }
        return parser
    }

    private static func end(of lines: [Data], from cut: Int) -> TranscriptReading {
        var parser = parser(of: lines[cut...], from: .midway)
        var reading = parser.reading()
        reading.mostBefore = 1000 + cut
        return reading
    }

    private static func whole(_ lines: [Data], endBegan cut: Int) -> TranscriptReading {
        var parser = parser(of: lines[..<cut], from: .ofFile)
        parser.countRecordsFromHere()
        for line in lines[cut...] { parser.consume(line: line) }
        return parser.reading()
    }

    @Test(arguments: 1..<eventful.count)
    func whatTheEndTellsIsInTheWhole(cut: Int) {
        let (end, whole) = (Self.end(of: Self.eventful, from: cut), Self.whole(Self.eventful, endBegan: cut))
        #expect(end.items.count == end.records.count && whole.items.count == whole.records.count)
        #expect(whole.items == TranscriptParser.parse(Data(Self.eventful.joined(separator: [0x0A]))))
        for (item, record) in zip(end.items, end.records) where item != nil {
            let same = zip(whole.items, whole.records).filter { $0.1 == record }.map(\.0)
            #expect(same.contains(item), "\(String(describing: item)) of the record \(record)")
        }
    }

    @Test(arguments: 1..<eventful.count)
    func wholeGoesOnFromTheEndWithoutAStart(cut: Int) {
        for mostBytes in [600, 2000, ConversationLine.mostBytes] {
            let end = Self.end(of: Self.eventful, from: cut)
            guard !end.items.isEmpty else { continue }
            var feed = ConversationFeed(mostBytes: mostBytes)
            var copy = ConversationCopy()
            for line in feed.lines(to: end, of: Self.session) { laid(line, on: &copy) }
            #expect(copy.hasEarlier)
            #expect(copy.items.first?.item != nil || copy.items.isEmpty)
            let whole = Self.whole(Self.eventful, endBegan: cut)
            let lines = feed.lines(to: whole, of: Self.session)
            let isRewritten = lines.contains { if case .start = $0 { true } else { false } }
            #expect(!isRewritten || mostBytes < ConversationLine.mostBytes || copy.items.isEmpty)
            for line in lines { laid(line, on: &copy) }
            while copy.hasEarlier { laid(feed.earlier(), on: &copy) }
            #expect(copy.items == whole.items.map { ConversationItem($0) })
        }
    }

    @Test func earlierWaitsForTheWhole() throws {
        let cut = Self.eventful.count / 2
        var feed = ConversationFeed()
        var copy = ConversationCopy()
        for line in feed.lines(to: Self.end(of: Self.eventful, from: cut), of: Self.session) { laid(line, on: &copy) }
        #expect(!feed.knowsEarlier)
        #expect(copy.first > 1000 && copy.hasEarlier)
        for line in feed.lines(to: Self.whole(Self.eventful, endBegan: cut), of: Self.session) { laid(line, on: &copy) }
        #expect(feed.knowsEarlier)
        laid(feed.earlier(), on: &copy)
        #expect(copy.first > 0 && !copy.hasEarlier)
        for number in [Int.min, -1, 0, copy.first + copy.items.count, Int.max] {
            #expect(throws: HostError.notFound) { try feed.item(number, of: copy.revision) }
        }
        #expect(try feed.item(copy.first, of: copy.revision) == copy.items.first)
    }

    @Test func taskListIsNotToldBeforeItIsKnown() {
        var talk = Talk()
        for number in 0..<3 { talk.task(number) }
        talk.answer("Three tasks")
        talk.task(3)
        talk.answer("Four")
        let cut = talk.lines.count - 6
        let told = Self.end(of: talk.lines, from: cut).items
        #expect(told == [.answer(markdown: "Three tasks"), nil, .answer(markdown: "Four")])
        guard case .tasks(let change)? = Self.whole(talk.lines, endBegan: cut).items[2] else {
            Issue.record("No list")
            return
        }
        #expect(change.done == 4)
    }

    @Test func longFileIsToldByItsEndThenWholeAndGrows() async throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "long.jsonl")
        var talk = Talk()
        for number in 0..<3000 { talk.answer("\(number) " + String(repeating: "x", count: 3000)) }
        try talk.data().write(to: file)
        let follow = LongTranscriptFollow(file: file, follower: InProcessHost.systemPlatform.follower)
        var readings = follow.readings().makeAsyncIterator()
        let end = try #require(try await readings.next())
        #expect(end.items.count >= LongTranscriptFollow.fewestItems && end.items.count < 3000)
        #expect(try #require(end.mostBefore) >= 3000 - end.items.count)

        var feed = ConversationFeed()
        var copy = ConversationCopy()
        for line in feed.lines(to: end, of: Self.session) { laid(line, on: &copy) }
        let whole = try #require(try await readings.next())
        #expect(whole.mostBefore == nil && whole.items.count == 3000)
        #expect(feed.lines(to: whole, of: Self.session).isEmpty)

        var more = Talk(last: talk.last, count: talk.count)
        more.answer("One more")
        // FSEvents tells of a write once its file is closed.
        try Self.change(file) { handle in
            try handle.seekToEnd()
            try handle.write(contentsOf: more.data())
        }
        let grown = try #require(try await readings.next())
        #expect(feed.lines(to: grown, of: Self.session).count == 1)

        try Self.change(file) { try $0.truncate(atOffset: 0) }
        let emptied = try #require(try await readings.next())
        #expect(emptied.items.isEmpty && emptied.mostBefore == nil)
        guard case .start(let start)? = feed.lines(to: emptied, of: Self.session).first else {
            Issue.record("Did not start over")
            return
        }
        #expect(start.from == 0 && start.items.isEmpty)
    }

    @Test func fileGoneWhileTheWholeIsReadIsStillToldWhole() async throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "long.jsonl")
        var talk = Talk()
        for number in 0..<1000 { talk.answer("\(number) " + String(repeating: "x", count: 3000)) }
        try talk.data().write(to: file)
        var last: TranscriptReading?
        for try await reading in LongTranscriptFollow(file: file, follower: GoneFile()).readings() { last = reading }
        #expect(last?.mostBefore == nil && last?.items.count == 1000)
    }

    @Test func endOfHugeRecordsIsToldByTheFewItHas() async throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "huge.jsonl")
        var talk = Talk()
        for number in 0..<12 { talk.answer("\(number) " + String(repeating: "x", count: 2 << 20)) }
        try talk.data().write(to: file)
        let follow = LongTranscriptFollow(file: file, follower: InProcessHost.systemPlatform.follower)
        var readings = follow.readings().makeAsyncIterator()
        let end = try #require(try await readings.next())
        #expect((1...4).contains(end.items.count) && end.mostBefore != nil)
    }

    private static func change(_ file: URL, _ change: (FileHandle) throws -> Void) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try change(handle)
    }

    @Test func shortFileIsToldWholeAtOnce() async throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "short.jsonl")
        try Data(Self.eventful.joined(separator: [0x0A]) + [0x0A]).write(to: file)
        let follow = LongTranscriptFollow(file: file, follower: InProcessHost.systemPlatform.follower)
        var readings = follow.readings().makeAsyncIterator()
        #expect(try await readings.next()?.mostBefore == nil)
    }
}

private struct GoneFile: FileFollower {
    func appends(to file: URL, from offset: UInt64) -> AsyncThrowingStream<FileAppend, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private struct Talk {
    private(set) var lines: [Data] = []
    var last: String?
    var count = 0

    init(last: String? = nil, count: Int = 0) {
        (self.last, self.count) = (last, count)
    }

    func data() -> Data { Data(lines.joined(separator: [0x0A]) + [0x0A]) }

    private mutating func put(_ type: String, _ fields: String, after parent: String?) {
        let uuid = "u\(count)"
        let parent = parent.map { #""\#($0)""# } ?? "null"
        count += 1
        lines.append(Data(#"{"type":"\#(type)","uuid":"\#(uuid)","parentUuid":\#(parent),\#(fields)}"#.utf8))
        last = uuid
    }

    mutating func prompt(_ text: String) {
        put("user", #""message":{"role":"user","content":"\#(text)"}"#, after: last)
    }

    mutating func answer(_ text: String) {
        put("assistant", #""message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}"#, after: last)
    }

    mutating func call(_ id: String, _ name: String, _ input: String) {
        let block = #"{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}"#
        put("assistant", #""message":{"role":"assistant","content":[\#(block)]}"#, after: last)
    }

    mutating func result(_ id: String, _ result: String, after parent: String? = nil) {
        let block = #"{"type":"tool_result","tool_use_id":"\#(id)","content":"output of \#(id)"}"#
        let message = #""message":{"role":"user","content":[\#(block)]},"toolUseResult":\#(result)"#
        put("user", message, after: parent ?? last)
    }

    mutating func atOnce(_ ids: [String]) {
        var calls: [String?] = []
        for id in ids {
            call(id, "Grep", #"{"pattern":"price"}"#)
            calls.append(last)
        }
        for (id, call) in zip(ids, calls) { result(id, "{}", after: call) }
    }

    mutating func task(_ number: Int) {
        call("make\(number)", "TaskCreate", #"{"subject":"Task \#(number)"}"#)
        result("make\(number)", #"{"task":{"id":"\#(number)","subject":"Task \#(number)"}}"#)
        call("end\(number)", "TaskUpdate", #"{"taskId":"\#(number)","status":"completed"}"#)
        result("end\(number)", #"{"statusChange":{"to":"completed"}}"#)
    }

    mutating func handback(from agent: String) {
        let origin = #""isMeta":true,"origin":{"kind":"peer","from":"\#(agent)","handback":true}"#
        put("user", #"\#(origin),"message":{"role":"user","content":"Report"}"#, after: last)
    }

    mutating func report(of call: String) {
        let text =
            "<task-notification><tool-use-id>\(call)</tool-use-id><status>completed</status>"
            + "<summary>Agent finished</summary></task-notification>"
        let message = #""message":{"role":"user","content":"\#(text)"}"#
        put("user", #""origin":{"kind":"task-notification"},\#(message)"#, after: last)
    }

    mutating func compaction() {
        let parent = last ?? ""
        put("system", #""subtype":"compact_boundary","logicalParentUuid":"\#(parent)""#, after: nil)
    }
}
