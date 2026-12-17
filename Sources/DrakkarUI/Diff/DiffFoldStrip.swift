import AppKit
import DrakkarCore

/// Review's strip over folded unchanged lines: its label between two runs of dashes on a band, a step on each side
/// of a long fold.
///
/// Shared by the diff and the transcript's edits.
struct DiffFoldStrip {
    /// Font of the dashes: the code font of the rows around.
    let dashFont: NSFont
    let labelFont: NSFont
    /// The least space left of the dashes when the visible part is too narrow to centre them.
    let inset: CGFloat

    /// Draws the strip into a flipped view.
    ///
    /// - Parameters:
    ///   - fold: What the strip says and the steps around its label.
    ///   - lit: The part under the mouse, drawn bright: what a press there opens. A fold that cannot open stays dim.
    ///   - rect: The band.
    ///   - visible: The part of the band in view; the dashes and label are centred in it, so they stay
    ///     in view when a long line scrolls the rows sideways.
    ///   - fill: Colour of the band.
    func draw(_ fold: DiffFold, lit: DiffFoldOpening? = nil, in rect: NSRect, visible: NSRect, fill: NSColor) {
        fill.setFill()
        rect.fill()
        let label = fold.label
        let steps = fold.steps
        let lit = fold.canExpand ? lit : nil
        // A fold without steps opens whole from anywhere, so all of it lights; otherwise the label or one side.
        func color(of part: DiffFoldOpening?) -> NSColor {
            let isLit = lit != nil && (steps.isEmpty || part == lit)
            return (isLit ? Theme.Color.textPrimary : Theme.Color.textMuted).nsColor
        }
        func dashes(_ string: String, _ part: DiffFoldOpening?) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: dashFont, .foregroundColor: color(of: part)])
        }
        func words(_ string: String, _ part: DiffFoldOpening?) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: labelFont, .foregroundColor: color(of: part)])
        }
        let text = words(label, .whole)
        let labelX = labelX(label, steps: steps, visible: visible)
        // Centre by the glyphs, not by the line box: the dashes sit mid-way between ascender and
        // descender, the label's capitals around half the cap height above the baseline.
        let dashesY = rect.midY - (dashFont.ascender - dashFont.descender) / 2
        let textY = rect.midY - (labelFont.ascender - labelFont.capHeight / 2)
        text.draw(at: NSPoint(x: labelX, y: textY))
        let gap = DesignTokens.Space.Base.s10

        var leftEdge = labelX - gap
        let abovePart: DiffFoldOpening? = steps.contains(.above) ? .step(.above) : nil
        if abovePart != nil {
            let tick = dashes(Self.tick, abovePart)
            let step = words(DiffFoldSide.above.stepLabel, abovePart)
            leftEdge -= tick.size().width
            tick.draw(at: NSPoint(x: leftEdge, y: dashesY))
            leftEdge -= gap + step.size().width
            step.draw(at: NSPoint(x: leftEdge, y: textY))
            leftEdge -= gap
        }
        let leftDashes = dashes(Self.dashes, abovePart)
        leftDashes.draw(at: NSPoint(x: leftEdge - leftDashes.size().width, y: dashesY))

        var rightEdge = labelX + text.size().width + gap
        let belowPart: DiffFoldOpening? = steps.contains(.below) ? .step(.below) : nil
        if belowPart != nil {
            let tick = dashes(Self.tick, belowPart)
            let step = words(DiffFoldSide.below.stepLabel, belowPart)
            tick.draw(at: NSPoint(x: rightEdge, y: dashesY))
            rightEdge += tick.size().width + gap
            step.draw(at: NSPoint(x: rightEdge, y: textY))
            rightEdge += step.size().width + gap
        }
        dashes(Self.dashes, belowPart).draw(at: NSPoint(x: rightEdge, y: dashesY))
    }

    /// Returns what a press at `x` opens: the label opens the whole fold, each side of it a step there.
    ///
    /// - Parameters:
    ///   - fold: The fold under the press.
    ///   - x: The press, in the strip's coordinates.
    ///   - visible: The part of the band in view.
    /// - Returns: The whole fold, or a step on a side that has one.
    func opening(of fold: DiffFold, atX x: CGFloat, visible: NSRect) -> DiffFoldOpening {
        guard !fold.steps.isEmpty else { return .whole }
        let start = labelX(fold.label, steps: fold.steps, visible: visible)
        let end = start + NSAttributedString(string: fold.label, attributes: [.font: labelFont]).size().width
        guard x < start || x > end else { return .whole }
        return .step(fold.side(preferring: x < start ? .above : .below))
    }

    /// Returns the label's left edge: centred in the visible part, and clear of the wider side when that is narrow.
    private func labelX(_ label: String, steps: [DiffFoldSide], visible: NSRect) -> CGFloat {
        let gap = DesignTokens.Space.Base.s10
        let dashesWidth = NSAttributedString(string: Self.dashes, attributes: [.font: dashFont]).size().width
        let tickWidth = NSAttributedString(string: Self.tick, attributes: [.font: dashFont]).size().width
        let stepWidth =
            steps.map {
                NSAttributedString(string: $0.stepLabel, attributes: [.font: labelFont]).size().width
            }.max() ?? 0
        let side = dashesWidth + gap + (steps.isEmpty ? 0 : stepWidth + gap + tickWidth + gap)
        let width = NSAttributedString(string: label, attributes: [.font: labelFont]).size().width
        return max(visible.minX + inset + side, (visible.midX - width / 2).rounded())
    }

    private static let dashes = "\u{2508}\u{2508}\u{2508}\u{2508}"
    /// The short run of dashes between a step and the label.
    private static let tick = "\u{2508}"
}
