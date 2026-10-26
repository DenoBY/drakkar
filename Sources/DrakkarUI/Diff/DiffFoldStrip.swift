import AppKit

/// Review's strip over folded unchanged lines: its label between two runs of dashes on a band.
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
    ///   - label: What the strip says, such as `40 lines hidden`.
    ///   - rect: The band.
    ///   - visible: The part of the band in view; the dashes and label are centred in it, so they stay
    ///     in view when a long line scrolls the rows sideways.
    ///   - fill: Colour of the band.
    func draw(_ label: String, in rect: NSRect, visible: NSRect, fill: NSColor) {
        fill.setFill()
        rect.fill()
        let color = Theme.Color.textMuted.nsColor
        let dashes = NSAttributedString(
            string: "\u{2508}\u{2508}\u{2508}\u{2508}",
            attributes: [.font: dashFont, .foregroundColor: color]
        )
        let text = NSAttributedString(string: label, attributes: [.font: labelFont, .foregroundColor: color])
        // Dashes on both sides keep the label itself in the middle.
        let dashesWidth = dashes.size().width
        let gap = Theme.Space.Base.s10
        let groupWidth = dashesWidth + gap + text.size().width + gap + dashesWidth
        let leftX = max(visible.minX + inset, (visible.midX - groupWidth / 2).rounded())
        let labelX = leftX + dashesWidth + gap
        let rightX = leftX + groupWidth - dashesWidth
        // Centre by the glyphs, not by the line box: the dashes sit mid-way between ascender and
        // descender, the label's capitals around half the cap height above the baseline.
        let dashesY = rect.midY - (dashFont.ascender - dashFont.descender) / 2
        dashes.draw(at: NSPoint(x: leftX, y: dashesY))
        text.draw(at: NSPoint(x: labelX, y: rect.midY - (labelFont.ascender - labelFont.capHeight / 2)))
        dashes.draw(at: NSPoint(x: rightX, y: dashesY))
    }
}
