import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct ConversationFeed {
    private(set) var session: AgentSession?
    private(set) var revision = 0
    private(set) var items: [TranscriptItem] = []
    private(set) var first = 0
    private let mostBytes: Int

    init(mostBytes: Int = ConversationLine.mostBytes) {
        self.mostBytes = mostBytes
    }

    mutating func lines(to latest: [TranscriptItem], of session: AgentSession?) -> [ConversationLine] {
        guard revision > 0, session == self.session, goesOn(in: latest), let changes = changes(to: latest) else {
            return [start(with: latest, of: session)]
        }
        items = latest
        return changes
    }

    mutating func earlier() -> ConversationLine {
        let end = first
        let page = lastItems(of: items[..<end])
        first = end - page.count
        return .earlier(from: first, items: page)
    }

    func item(_ number: Int, of revision: Int) throws(HostError) -> TranscriptItem {
        guard revision == self.revision else { throw .conflict }
        guard items.indices.contains(number) else { throw .notFound }
        return items[number]
    }

    private mutating func start(with latest: [TranscriptItem], of session: AgentSession?) -> ConversationLine {
        let end = lastItems(of: latest[...])
        self.session = session
        revision += 1
        items = latest
        first = latest.count - end.count
        return .start(session: session, revision: revision, from: first, items: end)
    }

    private func goesOn(in latest: [TranscriptItem]) -> Bool {
        latest.count >= items.count && zip(items, latest).allSatisfy { $0 == $1 || $0.isEarlierState(of: $1) }
    }

    /// `nil` when they outgrow a line: their client is better off with the end of the conversation.
    private func changes(to latest: [TranscriptItem]) -> [ConversationLine]? {
        var lines: [ConversationLine] = []
        var run: [ConversationItem] = []
        var bytes = 0
        for number in first..<max(first, latest.count) {
            if number < items.count, items[number] == latest[number] {
                if !run.isEmpty { lines.append(.changed(from: number - run.count, items: run)) }
                run = []
                continue
            }
            let item = ConversationItem(latest[number])
            bytes += Self.size(of: item)
            guard bytes <= mostBytes || (lines.isEmpty && run.isEmpty) else { return nil }
            run.append(item)
        }
        if !run.isEmpty { lines.append(.changed(from: latest.count - run.count, items: run)) }
        return lines
    }

    private func lastItems(of all: ArraySlice<TranscriptItem>) -> [ConversationItem] {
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
