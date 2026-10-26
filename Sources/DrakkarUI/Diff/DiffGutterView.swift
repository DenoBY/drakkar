import AppKit
import DrakkarCore

/// The columns left of a diff row's code: note dots, line numbers and the sign or Final's bar.
///
/// A subview of ``DiffContentView`` as tall as the rows, so it scrolls up and down with them; the rows
/// keep it at the left edge of the visible part while a long line scrolls the code sideways under it.
/// It draws over line rows only: folds, hunk headers and views below lines show through.
final class DiffGutterView: NSView {
    /// The rows the gutter belongs to, which own what it draws.
    weak var content: DiffContentView?

    override var isFlipped: Bool { true }

    // Clicks and the mouse cursor go to the rows, which know where the gutter stands.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        content?.drawGutter(in: dirtyRect)
    }
}

extension DiffContentView {
    /// Draws the gutter of the line rows in `dirtyRect`, in the coordinates of ``gutter``: the rows'
    /// y, and x from the gutter's left edge, as ``columns`` lay it out.
    func drawGutter(in dirtyRect: NSRect) {
        for index in layout.rows(from: dirtyRect.minY, to: dirtyRect.maxY) {
            guard case .line(let line) = rows[index] else { continue }
            drawGutter(of: line, index: index, top: layout.top(of: index))
        }
    }

    private func drawGutter(of line: DiffRowLine, index: Int, top: CGFloat) {
        // Opaque, so the code scrolled under the gutter does not show through.
        let rowRect = NSRect(x: 0, y: top, width: columns.codeX, height: metrics.rowHeight)
        Theme.Color.surfaceTerminal.nsColor.setFill()
        rowRect.fill()
        if let fill = rowFill(for: line.kind, index: index) {
            fill.setFill()
            rowRect.fill(using: .sourceOver)
        }
        let isCursor = showsCursor && cursorRow == index
        let isPicked = selectedRows?.contains(index) == true
        if isPicked {
            Theme.Color.diffSelection.nsColor.setFill()
            NSRect(x: selectionX, y: top, width: columns.codeX - selectionX, height: metrics.rowHeight).fill()
        }
        if noteLines.contains(line.id), line.id != hiddenNoteLine {
            drawCentered("●", color: Theme.Color.accent.nsColor, x: columns.noteX, width: metrics.noteColumn, top: top)
        }
        let numberColor = (isCursor || isPicked ? Theme.Color.textBody : Theme.Color.textFaint).nsColor
        if let right = columns.oldNumberRight, let number = line.oldNumber {
            drawRightAligned(String(number), color: numberColor, right: right, top: top)
        }
        if let number = line.newNumber {
            drawRightAligned(String(number), color: numberColor, right: columns.newNumberRight, top: top)
        }
        if mode == .final {
            drawFinalMarker(line.finalMarker, top: top)
        } else {
            drawSign(for: line.kind, top: top)
        }
    }

    private func drawSign(for kind: DiffLine.Kind, top: CGFloat) {
        let sign: (String, NSColor)? =
            switch kind {
            case .added: ("+", Theme.Color.statusDone.nsColor)
            case .removed: ("\u{2212}", Theme.Color.statusError.nsColor)
            case .context: nil
            }
        guard let sign else { return }
        drawCentered(sign.0, color: sign.1, x: columns.signX, width: columns.signWidth, top: top)
    }

    private func drawFinalMarker(_ marker: FinalMarker?, top: CGFloat) {
        guard let marker else { return }
        let bar = NSRect(x: columns.signX, y: top, width: metrics.finalBarWidth, height: metrics.rowHeight)
        switch marker {
        case .added:
            Theme.Color.statusDone.nsColor.setFill()
            bar.fill()
        case .modified:
            Theme.Color.statusWorking.nsColor.setFill()
            bar.fill()
        case .cutAbove:
            Theme.Color.statusError.nsColor.setFill()
            NSRect(x: bar.minX, y: bar.minY, width: bar.width, height: metrics.finalCutHeight).fill()
        case .cutBelow:
            Theme.Color.statusError.nsColor.setFill()
            NSRect(x: bar.minX, y: bar.maxY - metrics.finalCutHeight, width: bar.width, height: metrics.finalCutHeight)
                .fill()
        }
    }

    private func drawRightAligned(_ text: String, color: NSColor, right: CGFloat, top: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: metrics.codeFont, .foregroundColor: color]
        let width = CGFloat(text.utf16.count) * metrics.advance
        (text as NSString).draw(at: textOrigin(x: right - width, top: top), withAttributes: attributes)
    }

    private func drawCentered(_ text: String, color: NSColor, x: CGFloat, width: CGFloat, top: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: metrics.codeFont, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: textOrigin(x: x + (width - size.width) / 2, top: top), withAttributes: attributes)
    }
}
