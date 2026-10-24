import Foundation

/// The size, in points, the user dragged a resizable dialog to.
package struct DialogSize: Sendable, Hashable, Codable {
    package var width: Double
    package var height: Double

    package init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}
