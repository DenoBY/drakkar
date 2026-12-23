import CoreGraphics

/// How the left of the row over a commit's diff gives up room, part by part in the order the row ranks them, when it
/// does not fit before the view switch on the right, which stays whole.
enum CommitDiffHeaderFit {
    /// A text shorter than this says nothing: it goes instead.
    static let textMinimum = Scale.length(64)

    /// What a part does when there is no room for it.
    enum Give: Equatable {
        /// Goes as soon as it does not fit whole.
        case goes
        /// Shortens down to the width given and stays.
        case shortens(to: CGFloat)
        /// Shortens down to the width given, then goes.
        case shortensThenGoes(to: CGFloat)
    }

    /// One part of the left side, in its place from the left.
    struct Part: Equatable {
        /// As wide as it wants to be.
        var width: CGFloat
        /// The space before it, after a shown part; it goes with the part.
        var gap: CGFloat
        var gives: Give
        /// Parts give up room from the lowest rank; among equal ranks the one further right gives first.
        var rank: Int
    }

    /// Fits the parts into `budget`, the room from the first part to the view switch less a gap.
    ///
    /// - Parameters:
    ///   - budget: The room the left side has.
    ///   - parts: The shown parts from the left.
    /// - Returns: Each part's width in the same order; `nil` hides it.
    static func plan(budget: CGFloat, parts: [Part]) -> [CGFloat?] {
        var widths: [CGFloat?] = parts.map(\.width)
        let order = parts.indices.sorted { left, right in
            parts[left].rank != parts[right].rank ? parts[left].rank < parts[right].rank : left > right
        }
        for index in order {
            let excess = used(by: parts, widths) - budget
            guard excess > 0, let width = widths[index] else { continue }
            switch parts[index].gives {
            case .goes:
                widths[index] = nil
            case .shortens(let minimum):
                widths[index] = max(min(width, minimum), width - excess)
            case .shortensThenGoes(let minimum):
                widths[index] = width - excess >= minimum ? width - excess : nil
            }
        }
        // A part that went frees more than was missing: what gave up room takes it back, the last to give first.
        for index in order.reversed() where widths[index] != parts[index].width {
            var whole = widths
            whole[index] = parts[index].width
            let over = used(by: parts, whole) - budget
            let back: CGFloat? =
                switch parts[index].gives {
                case .goes: over <= 0 ? parts[index].width : nil
                case .shortens(let minimum), .shortensThenGoes(let minimum):
                    parts[index].width - max(0, over) >= minimum ? parts[index].width - max(0, over) : nil
                }
            if let back, back > widths[index] ?? 0 { widths[index] = back }
        }
        return widths
    }

    /// The room the parts take at `widths`: the first shown part has no gap before it.
    static func used(by parts: [Part], _ widths: [CGFloat?]) -> CGFloat {
        var sum: CGFloat = 0
        var first = true
        for (part, width) in zip(parts, widths) {
            guard let width else { continue }
            sum += width + (first ? 0 : part.gap)
            first = false
        }
        return sum
    }
}
