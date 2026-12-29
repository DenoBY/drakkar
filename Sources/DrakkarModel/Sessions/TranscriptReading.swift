package struct TranscriptReading: Sendable, Hashable {
    /// `nil` in an end for an item that depends on what came before it.
    package var items: [TranscriptItem?]
    /// The record each item came with, counted from the first of the end told before the whole; empty for a transcript
    /// that was told whole at once.
    package var records: [Int]
    /// No fewer than the items before an end; `nil` for a whole transcript.
    package var mostBefore: Int?

    package init(items: [TranscriptItem?], records: [Int] = [], mostBefore: Int? = nil) {
        self.items = items
        self.records = records
        self.mostBefore = mostBefore
    }
}
