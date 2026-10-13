import CoreGraphics

/// The scaling shared by the change maps beside the Review diff and the Files editor.
///
/// A document shorter than the map is not stretched, so a mark sits right beside its rows;
/// a longer one is scaled down to fit.
package enum ChangeMapScale {
    static func scale(documentHeight: CGFloat, mapHeight: CGFloat) -> CGFloat {
        documentHeight > mapHeight && documentHeight > 0 ? mapHeight / documentHeight : 1
    }

    /// Where a stretch `top...bottom` of the document sits on the map: at least `minimumHeight`
    /// high and never past the bottom of the map.
    package static func range(
        top: CGFloat,
        bottom: CGFloat,
        documentHeight: CGFloat,
        mapHeight: CGFloat,
        minimumHeight: CGFloat
    ) -> ClosedRange<CGFloat> {
        let scale = scale(documentHeight: documentHeight, mapHeight: mapHeight)
        let end = min(max(top * scale + minimumHeight, bottom * scale), max(mapHeight, minimumHeight))
        let start = min(top * scale, end - minimumHeight)
        return start...end
    }

    /// The document y a click at `mapY` points at.
    package static func documentY(forMapY mapY: CGFloat, documentHeight: CGFloat, mapHeight: CGFloat) -> CGFloat {
        mapY / scale(documentHeight: documentHeight, mapHeight: mapHeight)
    }
}
