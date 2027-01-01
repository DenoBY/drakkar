import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ConversationFeed {
    private(set) var session: AgentSession?
    /// Never one of an earlier stream: a client that comes back may still ask by it.
    private(set) var revision = Int.random(in: 0..<1 << 40)
    private(set) var hasBegun = false
    private var transcript = TranscriptReading(items: [])
    private var numberOfFirstRead = 0
    private var firstTold = 0
    private let mostBytes: Int
    private let mostBytesAtStart: Int

    private var items: [TranscriptItem?] { transcript.items }
    private var isWhole: Bool { transcript.mostBefore == nil }

    init(mostBytes: Int = ConversationLine.mostBytes, atStart: Int = ConversationLine.mostBytesAtStart) {
        self.mostBytes = mostBytes
        mostBytesAtStart = min(atStart, mostBytes)
    }

    var knowsEarlier: Bool { hasBegun && (firstTold > 0 || isWhole) }

    mutating func lines(to latest: TranscriptReading, of session: AgentSession?) -> [ConversationLine] {
        guard hasBegun, session == self.session else { return [start(with: latest, of: session)] }
        let isReadAnewFromItsEnd = isWhole && latest.mostBefore != nil
        if isReadAnewFromItsEnd { return [] }
        guard isWhole || keepsNumberOfFirstTold(in: latest), latest.items.count >= firstTold,
            keepsWhatTheClientLacks(latest.items)
        else { return [start(with: latest, of: session)] }
        let mayRenumber = !keepsPlaces(latest.items)
        guard let changes = changes(to: latest.items, revision: mayRenumber ? revision + 1 : revision) else {
            return [start(with: latest, of: session)]
        }
        if mayRenumber { revision += 1 }
        transcript = latest
        return changes
    }

    mutating func earlier() -> ConversationLine {
        let end = firstTold
        let page = lastItems(of: items[..<end], within: mostBytes)
        firstTold = end - page.count
        return .earlier(from: numberOfFirstRead + firstTold, items: page, isBeginning: isWhole && firstTold == 0)
    }

    func item(_ number: Int, of revision: Int) throws(HostError) -> ConversationItem {
        guard revision == self.revision else { throw .conflict }
        guard number >= numberOfFirstRead, items.indices.contains(number - numberOfFirstRead) else { throw .notFound }
        return ConversationItem(items[number - numberOfFirstRead], within: .ofOneItem)
    }

    private mutating func start(with latest: TranscriptReading, of session: AgentSession?) -> ConversationLine {
        let last = lastItems(of: latest.items[...], within: mostBytesAtStart)
        let mayBeMissingInTheWhole = latest.mostBefore == nil ? 0 : last.prefix { $0.item == nil }.count
        let end = Array(last.dropFirst(mayBeMissingInTheWhole))
        self.session = session
        revision += 1
        hasBegun = true
        transcript = latest
        numberOfFirstRead = latest.mostBefore ?? 0
        firstTold = latest.items.count - end.count
        let first = numberOfFirstRead + firstTold
        return .start(ConversationStart(session: session, revision: revision, from: first, items: end))
    }

    private mutating func keepsNumberOfFirstTold(in latest: TranscriptReading) -> Bool {
        guard latest.mostBefore != transcript.mostBefore else { return true }
        guard latest.mostBefore == nil, firstTold < items.count, let place = place(ofFirstToldIn: latest) else {
            return false
        }
        numberOfFirstRead += firstTold - place
        transcript = TranscriptReading(items: Array(latest.items[..<place]) + items[firstTold...])
        firstTold = place
        return numberOfFirstRead >= 0
    }

    private func place(ofFirstToldIn latest: TranscriptReading) -> Int? {
        let record = transcript.records[firstTold]
        let ofItsRecord = transcript.records[..<firstTold].reversed().prefix { $0 == record }.count
        guard let first = latest.records.firstIndex(of: record) else { return nil }
        let place = first + ofItsRecord
        return latest.records.indices.contains(place) && latest.records[place] == record ? place : nil
    }

    private func keepsWhatTheClientLacks(_ latest: [TranscriptItem?]) -> Bool {
        zip(items[..<firstTold], latest).allSatisfy { Self.isSame($0, orEarlierStateOf: $1) }
    }

    /// False while a result of one of several calls at once hides the others (``TranscriptParser``) too.
    private func keepsPlaces(_ latest: [TranscriptItem?]) -> Bool {
        latest.count >= items.count && zip(items, latest).allSatisfy { Self.isSame($0, orEarlierStateOf: $1) }
    }

    private static func isSame(_ item: TranscriptItem?, orEarlierStateOf later: TranscriptItem?) -> Bool {
        guard item != later, let item else { return true }
        return later.map(item.isEarlierState) ?? false
    }

    /// `nil` when they outgrow a line: their client is better off with the end of the conversation.
    private func changes(to latest: [TranscriptItem?], revision: Int) -> [ConversationLine]? {
        var lines: [ConversationLine] = []
        var run: [ConversationItem] = []
        var bytes = 0
        func endRun(before index: Int, count: Int) {
            let change = ConversationChange(
                revision: revision,
                from: numberOfFirstRead + index - run.count,
                items: run,
                count: numberOfFirstRead + count
            )
            lines.append(.changed(change))
            run = []
        }
        for index in firstTold..<latest.count {
            if index < items.count, items[index] == latest[index] {
                if !run.isEmpty { endRun(before: index, count: min(items.count, latest.count)) }
                continue
            }
            let item = ConversationItem(latest[index])
            bytes += Self.size(of: item)
            guard bytes <= mostBytes || (lines.isEmpty && run.isEmpty) else { return nil }
            run.append(item)
        }
        if !run.isEmpty || (lines.isEmpty && latest.count < items.count) {
            endRun(before: latest.count, count: latest.count)
        }
        return lines
    }

    private func lastItems(of all: ArraySlice<TranscriptItem?>, within mostBytes: Int) -> [ConversationItem] {
        var taken: [ConversationItem] = []
        var bytes = 0
        for item in all.reversed() {
            let listed = ConversationItem(item)
            bytes += Self.size(of: listed)
            guard bytes <= mostBytes || taken.isEmpty else { break }
            taken.append(listed)
        }
        return taken.reversed()
    }

    private static func size(of item: ConversationItem) -> Int {
        (try? RPCCoding.encoder.encode(item).count) ?? 0
    }
}

extension TranscriptItem {
    fileprivate func isEarlierState(of later: TranscriptItem) -> Bool {
        switch (self, later) {
        case (.toolCall(let call), .toolCall(let after)): call.id == after.id
        case (.toolCall(let call), .edit(let after)): call.id == after.id
        case (.edit(let edit), .edit(let after)): edit.id == after.id
        case (.task(let task), .task(let after)): task.call?.id == after.call?.id
        case (.tasks, .tasks): true
        default: false
        }
    }
}
