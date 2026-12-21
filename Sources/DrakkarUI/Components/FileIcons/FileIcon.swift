import AppKit
import DrakkarCore

/// What the icon slot of a file or folder row shows.
package enum FileIconContent: Equatable {
    /// The type's Material icon.
    case type(FileType)
    /// A line icon: folders, files of a type v1 has no icon for, notes such as the lock.
    case outline(Icon)

    /// A folder: always the plain outline, never an icon by name.
    package static let folder = FileIconContent.outline(.folder)

    /// The icon of a file by its name or path; the plain file outline for an unknown type.
    package init(fileName: String) {
        self = FileType.of(fileName).map(FileIconContent.type) ?? .outline(.file)
    }
}

/// Draws file-type icons.
///
/// A type icon fills the 16-point slot; a line icon keeps its own smaller size, centred in it.
/// Selection never changes an icon.
package enum FileIcon {
    /// The icon slot of a file row.
    package static let slot: CGFloat = 16
    /// From the slot to the file or folder name in the Files, Review and Commit trees; a link's badge ends at the
    /// name's frame, so the name's own inset keeps it off the text.
    package static var nameGap: CGFloat { DesignTokens.Space.s3 }
    /// The line icons' size in tree rows, as before the type icons.
    package static let outline: CGFloat = 14

    /// Draws `content` centred in `rect` of the current flipped context.
    /// - Parameters:
    ///   - content: The type icon or line icon to draw.
    ///   - rect: The slot, usually ``slot`` square.
    ///   - outlineSize: Size of a line icon; a type icon is always ``slot``.
    ///   - outlineColor: Stroke colour of a line icon; a type icon keeps its own colours.
    ///   - outlineFill: Fill inside a line icon, such as an excluded folder's; `nil` for none.
    package static func draw(
        _ content: FileIconContent,
        in rect: NSRect,
        outlineSize: CGFloat = outline,
        outlineColor: RGBA,
        outlineFill: RGBA? = nil
    ) {
        switch content {
        case .outline(let icon):
            let side = min(outlineSize, rect.width, rect.height)
            IconView.draw(icon, color: outlineColor, fill: outlineFill, in: centred(side, in: rect, scale: 1))
        case .type(let type):
            let scale = deviceScale()
            guard let image = image(type, scale: scale) else {
                Icon.file.draw(
                    in: centred(min(outlineSize, rect.width), in: rect, scale: 1),
                    color: outlineColor.nsColor,
                    lineWidth: Icon.file.strokeWidth
                )
                return
            }
            image.draw(
                in: centred(slot, in: rect, scale: scale),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        }
    }

    /// A `side`-point square centred in `rect`, on whole device pixels so a bitmap stays sharp.
    private static func centred(_ side: CGFloat, in rect: NSRect, scale: CGFloat) -> NSRect {
        let snap = { (value: CGFloat) in (value * scale).rounded() / scale }
        return NSRect(x: snap(rect.midX - side / 2), y: snap(rect.midY - side / 2), width: side, height: side)
    }

    /// Pixels per point of the context being drawn into: 2 on Retina, or a snapshot's own scale.
    private static func deviceScale() -> CGFloat {
        guard let context = NSGraphicsContext.current?.cgContext else { return 2 }
        let transform = context.userSpaceToDeviceSpaceTransform
        return max(1, (abs(transform.a) + abs(transform.b)).rounded())
    }

    private struct CacheKey: Hashable {
        let type: FileType
        let scale: CGFloat
    }

    private static var images: [CacheKey: NSImage] = [:]

    /// The type's icon rasterised once per scale: an SVG image re-renders its document on every draw.
    static func image(_ type: FileType, scale: CGFloat) -> NSImage? {
        let key = CacheKey(type: type, scale: scale)
        if let image = images[key] { return image }
        let pixels = Int((slot * scale).rounded())
        guard let source = MaterialFileIcons.svg[type], let svg = NSImage(data: Data(source.utf8)),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: pixels,
                height: pixels,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        svg.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let bitmap = context.makeImage() else { return nil }
        let image = NSImage(cgImage: bitmap, size: NSSize(width: slot, height: slot))
        images[key] = image
        return image
    }
}

/// A file row's icon slot, ``FileIcon/slot`` square.
package final class FileIconView: NSView {
    /// The icon shown.
    package var content: FileIconContent {
        didSet { if content != oldValue { needsDisplay = true } }
    }
    /// Stroke colour of a line icon.
    package var outlineColor: RGBA {
        didSet { if outlineColor != oldValue { needsDisplay = true } }
    }
    /// Fill inside a line icon: an excluded folder's dark red-brown; `nil` for none.
    package var outlineFill: RGBA? {
        didSet { if outlineFill != oldValue { needsDisplay = true } }
    }
    private let outlineSize: CGFloat

    /// Creates a slot; `outlineSize` is the size of a line icon in it.
    package init(
        _ content: FileIconContent = .outline(.file),
        outlineSize: CGFloat = FileIcon.outline,
        outlineColor: RGBA = Theme.Color.textMuted
    ) {
        self.content = content
        self.outlineSize = outlineSize
        self.outlineColor = outlineColor
        super.init(frame: NSRect(x: 0, y: 0, width: FileIcon.slot, height: FileIcon.slot))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: FileIcon.slot, height: FileIcon.slot)
    }

    override package var isFlipped: Bool { true }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override package func draw(_ dirtyRect: NSRect) {
        FileIcon.draw(
            content,
            in: bounds,
            outlineSize: outlineSize,
            outlineColor: outlineColor,
            outlineFill: outlineFill
        )
    }
}
