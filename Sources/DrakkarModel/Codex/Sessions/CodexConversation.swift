package struct CodexConversation: Sendable, Hashable {
    /// Codex does not tell how many items came before a page, and the file of a forked conversation holds only its own
    /// part: no machine could hold this many.
    package static let mostItemsBefore = 1 << 40

    private var turns: [CodexTurn] = []
    private var isWhole = false
    private var firstOfEnd: String?

    package init() {}

    package var hasNothing: Bool { turns.isEmpty }

    package mutating func begin(withEnd end: [CodexTurn]) {
        (turns, isWhole, firstOfEnd) = (end, false, end.first?.id)
    }

    package mutating func take(whole: [CodexTurn]) {
        (turns, isWhole) = (whole, true)
    }

    package mutating func goOn(withEnd end: [CodexTurn]) -> Bool {
        guard isWhole, let place = place(of: end.first?.id) else { return false }
        turns.replaceSubrange(place..., with: end)
        return true
    }

    package var reading: TranscriptReading {
        let told = CodexTranscript.items(ofEach: turns)
        let firstOfEnd = isWhole ? place(of: firstOfEnd) : 0
        return TranscriptReading(
            items: told.flatMap(\.self),
            records: firstOfEnd.map { first in
                told.enumerated().flatMap { Array(repeating: $0 - first, count: $1.count) }
            } ?? [],
            mostBefore: isWhole ? nil : Self.mostItemsBefore
        )
    }

    private func place(of turn: String?) -> Int? { turns.lastIndex { $0.id == turn } }
}
