import CoreGraphics

/// How the left of Review's footer gives up room when it does not fit beside the actions on the right,
/// step by step: the notes label shortens, Copy and Clear fold into ⋯, the label goes, Send shortens.
struct ReviewFooterFit: Equatable {
    /// Width of the notes label; `nil` hides it.
    var label: CGFloat?
    /// Copy and Clear are in the ⋯ menu.
    var folds = false
    /// Send reads only `Send`.
    var shortSend = false

    /// Natural widths of the left side's parts; `send` is `nil` when Send is not shown.
    struct Widths {
        var label: CGFloat
        var send: CGFloat?
        var shortSend: CGFloat
        var copy: CGFloat
        var clear: CGFloat
        var more: CGFloat
    }

    /// A label shorter than this says nothing: it goes instead.
    static let labelMinimum = Scale.length(64)

    /// Fits the left side into `budget`, the width from the left edge to the right side's first action less a gap.
    ///
    /// - Parameters:
    ///   - budget: The room the left side has.
    ///   - widths: Its parts as wide as they want to be.
    ///   - hasNotes: Send, Copy and Clear show only with notes.
    ///   - gap: The space between two parts.
    /// - Returns: The label's width, or none, and whether Copy and Clear fold and Send shortens.
    static func plan(budget: CGFloat, widths: Widths, hasNotes: Bool, gap: CGFloat) -> ReviewFooterFit {
        let minimum = labelMinimum
        guard hasNotes else {
            let label = min(widths.label, budget)
            return ReviewFooterFit(label: label >= minimum ? label : nil)
        }
        func row(_ parts: [CGFloat?]) -> CGFloat {
            let present = parts.compactMap(\.self)
            return present.reduce(0, +) + gap * CGFloat(max(0, present.count - 1))
        }
        let actions = row([widths.send, widths.copy, widths.clear])
        if row([widths.label, actions]) <= budget { return ReviewFooterFit(label: widths.label) }
        if row([minimum, actions]) <= budget { return ReviewFooterFit(label: budget - actions - gap) }
        let folded = row([widths.send, widths.more])
        if row([minimum, folded]) <= budget {
            return ReviewFooterFit(label: min(widths.label, budget - folded - gap), folds: true)
        }
        if folded <= budget || widths.send == nil { return ReviewFooterFit(label: nil, folds: true) }
        let rest = budget - row([widths.shortSend, widths.more]) - gap
        return ReviewFooterFit(label: rest >= minimum ? min(widths.label, rest) : nil, folds: true, shortSend: true)
    }
}
