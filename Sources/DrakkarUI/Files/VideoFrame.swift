import CoreGraphics

/// The picture of a video as the viewer shows it: turned as the video asks, fitted into the view.
enum VideoFrame {
    /// Returns the size of the picture as played: the track's natural size turned by its transform.
    ///
    /// A phone stores a portrait video on its side, 1920 × 1080, with a quarter turn: it plays 1080 × 1920.
    ///
    /// - Parameters:
    ///   - natural: The track's size as stored, in pixels.
    ///   - transform: The track's preferred transform.
    /// - Returns: The size in whole pixels.
    static func shownSize(natural: CGSize, transform: CGAffineTransform) -> CGSize {
        let turned = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(turned.width).rounded(), height: abs(turned.height).rounded())
    }

    /// Returns where the picture stands: as large as fits into `area` less `margin` on every side, in its middle.
    ///
    /// A picture smaller than the room keeps its own size, as a small image does in the picture viewer.
    ///
    /// - Parameters:
    ///   - size: The picture's size as played.
    ///   - area: The viewer's bounds.
    ///   - margin: Space kept free on every side.
    /// - Returns: The rectangle in whole points; the area less the margins when the size is empty, and an empty
    ///   rectangle in the middle when the margins leave no room.
    static func fitted(_ size: CGSize, in area: CGRect, margin: CGFloat) -> CGRect {
        let room = area.insetBy(dx: margin, dy: margin)
        guard !room.isNull, room.width > 0, room.height > 0 else {
            return CGRect(x: area.midX, y: area.midY, width: 0, height: 0)
        }
        guard size.width > 0, size.height > 0 else { return room }
        let scale = min(1, room.width / size.width, room.height / size.height)
        let width = (size.width * scale).rounded()
        let height = (size.height * scale).rounded()
        return CGRect(
            x: (room.midX - width / 2).rounded(),
            y: (room.midY - height / 2).rounded(),
            width: width,
            height: height
        )
    }
}
