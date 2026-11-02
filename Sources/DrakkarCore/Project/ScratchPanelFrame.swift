import Foundation

/// Where the user put the Scratch panel and how large they dragged it, in points from the top left of the window.
package struct ScratchPanelFrame: Sendable, Hashable, Codable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}
