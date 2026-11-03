import Foundation

/// Where the user left the Scratch window and how large they made it: its frame on the screens, in points from
/// the bottom left of the main screen, as `NSWindow` counts.
package struct ScratchWindowSavedFrame: Sendable, Hashable, Codable {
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
