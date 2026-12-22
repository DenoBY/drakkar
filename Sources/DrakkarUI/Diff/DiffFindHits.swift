import DrakkarCore
import DrakkarModel

struct DiffFindHits {
    private var matches: [DiffTextMatch] = []
    private var current: Int?
    /// The text of the rows on screen; `nil` until asked for after they change.
    private var text: DiffFindText?

    mutating func text(of rows: [DiffRow]) -> DiffFindText {
        if let text { return text }
        let made = DiffFindText(rows.compactMap(\.line))
        text = made
        return made
    }

    mutating func rowsDidChange() { text = nil }

    mutating func show(_ matches: [DiffTextMatch], current: Int?) {
        self.matches = matches
        self.current = current
    }

    var highlights: [DiffLineID: [LineHighlight]] {
        var highlights: [DiffLineID: [LineHighlight]] = [:]
        for (index, match) in matches.enumerated() {
            let style: LineHighlight.Style = index == current ? .currentSearchMatch : .searchMatch
            highlights[match.line, default: []].append(LineHighlight(range: match.range, style: style))
        }
        return highlights
    }
}
