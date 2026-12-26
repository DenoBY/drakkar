import AppKit
import DrakkarCore
import DrakkarModel
import SwiftUI

extension AgentKind {
    package var menuTitle: String { isAgent ? displayName : name.capitalized }

    package var newTabTitle: String { "New \(menuTitle) Tab" }
}

/// Agents' marks drawn as shapes, such as claude's starburst in place of its text mark `✻`.
///
/// `AgentKind.mark` stays text for words that leave the interface; labels draw it with
/// ``TextLabel/showMarked(_:)``, other text with ``NSAttributedString/drawingAgentMarks()``.
package enum AgentMark {
    /// The agents whose mark is drawn rather than set as text.
    static let drawn = AgentKind.allCases.filter { outline(of: $0) != nil }

    /// The shape of the mark of `kind` on a ``grid``-point square, y down; `nil` for a mark that stays
    /// text, such as a shell's `❯`.
    static func outline(of kind: AgentKind) -> CGPath? {
        switch kind {
        case .claude: claudeOutline
        case .codex: codexOutline
        #if DEBUG
            case .fake: nil
        #endif
        case .shell: nil
        }
    }

    /// The mark of `kind`, `size` points square, in `color`; `nil` for a mark that stays text.
    package static func image(of kind: AgentKind, size: CGFloat, color: NSColor) -> NSImage? {
        guard let outline = outline(of: kind) else { return nil }
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let key = ImageKey(
            kind: kind,
            size: size,
            color: [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
        )
        if let cached = images[key] { return cached }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(rect.width, rect.height) / grid
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: scale, y: scale)
            context.addPath(outline)
            context.setFillColor(rgb.cgColor)
            context.fillPath()
            return true
        }
        image.accessibilityDescription = kind.displayName
        images[key] = image
        return image
    }

    /// The mark of `kind` in its colour as text in `font`: drawn for an agent that has a drawn mark, its
    /// text mark otherwise.
    package static func string(of kind: AgentKind, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: kind.mark, attributes: [.font: font, .foregroundColor: kind.markColor.nsColor])
            .drawingAgentMarks()
    }

    /// The image of the mark of `kind` as tall as `font` is big, centred on its capitals, ready to sit in text.
    static func attachment(of kind: AgentKind, font: NSFont, color: NSColor) -> NSTextAttachment? {
        let size = font.pointSize
        guard let image = image(of: kind, size: size, color: color) else { return nil }
        let attachment = AgentMarkAttachment(kind)
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: ((font.capHeight - size) / 2).rounded(), width: size, height: size)
        return attachment
    }

    /// Draws `text` in `label` when it is one drawn mark and nothing else: on the text's baseline, centred
    /// in a label narrower than the mark with the field's insets; returns false, drawing nothing, for other text.
    static func drawAlone(_ text: String, font: NSFont, color: RGBA, in label: NSTextField) -> Bool {
        guard let kind = drawn.first(where: { $0.mark == text }),
            let attachment = attachment(of: kind, font: font, color: color.nsColor),
            let image = attachment.image
        else { return false }
        let bounds = label.bounds
        let textRect = label.cell?.titleRect(forBounds: bounds) ?? bounds
        let alignment = label.alignment
        let size = attachment.bounds.width
        let x =
            bounds.width < size + 2 * (textRect.minX - bounds.minX) || alignment == .center
            ? bounds.midX - size / 2 : (alignment == .right ? textRect.maxX - size : textRect.minX)
        // Flipped: the baseline sits the font's ascent below the top of the text.
        let baseline = textRect.minY + font.ascender
        let rect = NSRect(x: x, y: baseline - attachment.bounds.maxY, width: size, height: size)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        return true
    }

    /// `text` as VoiceOver says it: the drawn marks and the spaces after them left out, as in
    /// `Ask Claude to fix`; a mark alone is its agent's name.
    package static func spoken(_ text: String) -> String {
        var spoken = text
        for kind in drawn {
            if text == kind.mark { return kind.displayName }
            spoken = spoken.replacing(kind.mark + " ", with: "").replacing(kind.mark, with: "")
        }
        return spoken
    }

    /// The side of the square the outlines are drawn on.
    private static let grid: CGFloat = 125

    private struct ImageKey: Hashable {
        let kind: AgentKind
        let size: CGFloat
        let color: [CGFloat]
    }

    private static var images: [ImageKey: NSImage] = [:]

    /// Claude's official mark, `assets/claude-mark.svg`.
    private static let claudeOutline = SVGPath.path(
        "M54.375 118.75L56.125 111L58.125 101L59.75 93L61.25 83.125L62.125 79.875L62 79.625L61.375 79.75"
            + "L53.875 90L42.5 105.375L33.5 114.875L31.375 115.75L27.625 113.875L28 110.375L30.125 107.375"
            + "L42.5 91.5L50 81.625L54.875 76L54.75 75.25H54.5L21.5 96.75L15.625 97.5L13 95.125L13.375 91.25"
            + "L14.625 90L24.5 83.125L49.125 69.375L49.5 68.125L49.125 67.5H47.875L43.75 67.25L29.75 66.875"
            + "L17.625 66.375L5.75 65.75L2.75 65.125L0 61.375L0.25 59.5L2.75 57.875L6.375 58.125L14.25 58.75"
            + "L26.125 59.5L34.75 60L47.5 61.375H49.5L49.75 60.5L49.125 60L48.625 59.5L36.25 51.25L23 42.5"
            + "L16 37.375L12.25 34.75L10.375 32.375L9.625 27.125L13 23.375L17.625 23.75L18.75 24L23.375 27.625"
            + "L33.25 35.25L46.25 44.875L48.125 46.375L49 45.875V45.5L48.125 44.125L41.125 31.375L33.625 18.375"
            + "L30.25 13L29.375 9.75C29.0417 8.625 28.875 7.375 28.875 6L32.75 0.750006L34.875 0L40.125 0.750006"
            + "L42.25 2.625L45.5 10L50.625 21.625L58.75 37.375L61.125 42.125L62.375 46.375L62.875 47.75H63.75V47"
            + "L64.375 38L65.625 27.125L66.875 13.125L67.25 9.125L69.25 4.375L73.125 1.87501L76.125 3.25"
            + "L78.625 6.875L78.25 9.125L76.875 18.75L73.875 33.875L72 44.125H73.125L74.375 42.75L79.5 36"
            + "L88.125 25.25L91.875 21L96.375 16.25L99.25 14H104.625L108.5 19.875L106.75 26L101.25 33"
            + "L96.625 38.875L90 47.75L86 54.875L86.375 55.375H87.25L102.125 52.125L110.25 50.75L119.75 49.125"
            + "L124.125 51.125L124.625 53.125L122.875 57.375L112.625 59.875L100.625 62.25L82.75 66.5L82.5 66.625"
            + "L82.75 67L90.75 67.75L94.25 68H102.75L118.5 69.125L122.625 71.875L125 75.125L124.625 77.75"
            + "L118.25 80.875L109.75 78.875L89.75 74.125L83 72.5H82V73L87.75 78.625L98.125 88L111.25 100.125"
            + "L111.875 103.125L110.25 105.625L108.5 105.375L97 96.625L92.5 92.75L82.5 84.375H81.875V85.25"
            + "L84.125 88.625L96.375 107L97 112.625L96.125 114.375L92.875 115.5L89.5 114.875L82.25 104.875"
            + "L74.875 93.5L68.875 83.375L68.25 83.875L64.625 121.625L63 123.5L59.25 125L56.125 122.625"
            + "L54.375 118.75Z"
    )

    /// OpenAI's own mark.
    private static let codexOutline = SVGPath.path(
        "M47.94 45.09L47.94 33.32C47.94 32.33 48.32 31.59 49.18 31.09L72.84 17.47"
            + "C76.07 15.61 79.91 14.74 83.87 14.74C98.73 14.74 108.15 26.27 108.15 38.53"
            + "C108.15 39.4 108.15 40.39 108.03 41.37L83.49 27.01C82.13 26.14 80.4 26.14 79.04 27.01"
            + "L47.94 45.09ZM103.2 90.93L103.2 62.81C103.2 61.08 102.45 59.84 100.96 58.97L69.87 40.89"
            + "L80.03 35.06C80.78 34.57 81.75 34.57 82.51 35.06L106.17 48.69"
            + "C112.98 52.65 117.57 61.08 117.57 69.26C117.57 78.67 111.99 87.34 103.19 90.94ZM40.64 66.16"
            + "L30.48 60.21C29.61 59.72 29.23 58.97 29.23 57.98L29.23 30.72C29.23 17.47 39.39 7.43 53.15 7.43"
            + "C58.35 7.43 63.18 9.17 67.27 12.27L42.86 26.39C41.38 27.26 40.64 28.49 40.64 30.23L40.64 66.16Z"
            + "M62.5 78.79L47.94 70.61L47.94 53.27L62.5 45.09L77.06 53.27L77.06 70.61L62.5 78.79ZM71.85 116.45"
            + "C66.65 116.45 61.82 114.72 57.73 111.62L82.14 97.49C83.62 96.63 84.36 95.39 84.36 93.66"
            + "L84.36 57.73L94.65 63.68C95.52 64.17 95.89 64.92 95.89 65.91L95.89 93.16"
            + "C95.89 106.42 85.6 116.45 71.85 116.45ZM42.49 88.83L18.83 75.2C12.02 71.23 7.43 62.81 7.43 54.64"
            + "C7.4 45.13 13.13 36.56 21.93 32.95L21.93 61.2C21.93 62.93 22.67 64.17 24.16 65.04L55.13 83.01"
            + "L44.97 88.83C44.22 89.32 43.25 89.32 42.49 88.83ZM41.13 109.14"
            + "C27.13 109.14 16.85 98.61 16.85 85.6C16.85 84.61 16.97 83.62 17.09 82.64L41.5 96.75"
            + "C42.99 97.62 44.47 97.62 45.96 96.75L77.05 78.79L77.05 90.56C77.05 91.55 76.69 92.3 75.82 92.79"
            + "L52.16 106.42C48.93 108.28 45.09 109.14 41.13 109.14ZM71.85 123.88"
            + "C86.57 123.88 99.26 113.53 102.2 99.11C116.08 95.52 125 82.5 125 69.25"
            + "C125 60.58 121.29 52.16 114.59 46.08C115.21 43.48 115.58 40.88 115.58 38.28"
            + "C115.58 20.57 101.21 7.31 84.61 7.31C81.27 7.31 78.05 7.8 74.82 8.92"
            + "C69.04 3.23 61.26 0.03 53.15 0C38.43 -0 25.75 10.36 22.8 24.78C8.92 28.37 0 41.38 0 54.64"
            + "C0 63.31 3.71 71.73 10.41 77.8C9.79 80.41 9.42 83.01 9.42 85.61"
            + "C9.42 103.32 23.79 116.58 40.39 116.58C43.73 116.58 46.95 116.08 50.18 114.97"
            + "C55.96 120.66 63.74 123.86 71.85 123.89Z"
    )
}

extension NSAttributedString {
    /// The text with each drawn agent mark in it, such as claude's `✻`, replaced by the mark's image:
    /// as tall as the font there is big and filled with the text colour there.
    package func drawingAgentMarks() -> NSAttributedString {
        let text = string
        guard AgentMark.drawn.contains(where: { text.contains($0.mark) }) else { return self }
        let result = NSMutableAttributedString(attributedString: self)
        for kind in AgentMark.drawn {
            for range in text.ranges(of: kind.mark).reversed() {
                let location = NSRange(range, in: text)
                let attributes = attributes(at: location.location, effectiveRange: nil)
                // swiftlint:disable:next font_mixed_by_hand - text that names no font
                let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: NSFont.systemFontSize)
                let color = attributes[.foregroundColor] as? NSColor ?? kind.markColor.nsColor
                guard let attachment = AgentMark.attachment(of: kind, font: font, color: color) else { continue }
                let mark = NSMutableAttributedString(attachment: attachment)
                // The font and paragraph stay, so the line keeps its height and alignment.
                mark.addAttributes(attributes, range: NSRange(location: 0, length: mark.length))
                result.replaceCharacters(in: location, with: mark)
            }
        }
        return result
    }

    /// The text with each drawn agent mark read as its text mark, such as `✻`.
    package var agentMarksAsText: String {
        let text = NSMutableString(string: string)
        let whole = NSRange(location: 0, length: length)
        enumerateAttribute(.attachment, in: whole, options: .reverse) { value, range, _ in
            if let mark = value as? AgentMarkAttachment { text.replaceCharacters(in: range, with: mark.kind.mark) }
        }
        return text as String
    }

    /// True when the text holds a drawn agent mark.
    var hasDrawnAgentMarks: Bool {
        var found = false
        enumerateAttribute(.attachment, in: NSRange(location: 0, length: length)) { value, _, stop in
            if value is AgentMarkAttachment {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}

/// The image of an agent's mark in text, which remembers whose mark it is.
nonisolated final class AgentMarkAttachment: NSTextAttachment {
    let kind: AgentKind

    init(_ kind: AgentKind) {
        self.kind = kind
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

extension TextLabel {
    /// Creates a label showing the mark of `kind` in its colour (``AgentKind/markColor``).
    package convenience init(mark kind: AgentKind, font: NSFont) {
        self.init("", font: font, color: kind.markColor)
        showMark(of: kind)
    }

    /// Creates a label showing the mark of `kind` in its colour, in the font of `style`.
    package convenience init(mark kind: AgentKind, style: TextStyle) {
        self.init(mark: kind, font: style.nsFont)
    }

    /// Creates a label of `text` that draws the agent marks in it (``showMarked(_:)``).
    package convenience init(marked text: String, font: NSFont, color: RGBA) {
        self.init("", font: font, color: color)
        showMarked(text)
    }

    /// Creates a label of `text` in a token style that draws the agent marks in it (``showMarked(_:)``).
    package convenience init(marked text: String, style: TextStyle, color: RGBA) {
        self.init("", style: style, color: color)
        showMarked(text)
    }

    /// Shows the mark of `kind` in its colour.
    package func showMark(of kind: AgentKind) {
        color = kind.markColor
        showMarked(kind.mark)
    }
}

extension Text {
    /// The mark of `kind` in its colour for SwiftUI text in `font`: drawn and sitting on the capitals as in
    /// AppKit labels for an agent that has a drawn mark, its text mark otherwise.
    static func agentMark(_ kind: AgentKind, font: NSFont) -> Text {
        guard let attachment = AgentMark.attachment(of: kind, font: font, color: kind.markColor.nsColor),
            let image = attachment.image
        else {
            return Text(kind.mark).foregroundStyle(kind.markColor.color)
        }
        return Text(Image(nsImage: image)).baselineOffset(attachment.bounds.minY)
            .accessibilityLabel(kind.displayName)
    }

    /// `text` with each drawn agent mark in it, such as claude's `✻`, as its image sitting on the capitals of `font`:
    /// in the agent's colour when `accentsMarks`, else in `color` as the words around it.
    static func agentMarked(_ text: String, font: NSFont, color: Color, accentsMarks: Bool) -> Text {
        var result = Text(verbatim: "")
        var rest = Substring(text)
        while let (kind, range) = AgentMark.drawn.compactMap({ kind in rest.range(of: kind.mark).map { (kind, $0) } })
            .min(by: { $0.1.lowerBound < $1.1.lowerBound })
        {
            let markColor = accentsMarks ? kind.markColor.nsColor : NSColor(color)
            let before = Text(verbatim: String(rest[..<range.lowerBound]))
            if let attachment = AgentMark.attachment(of: kind, font: font, color: markColor),
                let image = attachment.image
            {
                let mark = Text(Image(nsImage: image)).baselineOffset(attachment.bounds.minY)
                result = Text("\(result)\(before)\(mark)")
            } else {
                result = Text("\(result)\(before)\(Text(verbatim: kind.mark))")
            }
            rest = rest[range.upperBound...]
        }
        return Text("\(result)\(Text(verbatim: String(rest)))")
    }
}
