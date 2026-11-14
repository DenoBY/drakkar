import DrakkarHost
import DrakkarModel

/// Says every port is free, so the blocks given depend only on the markers.
package struct FreePorts: PortProbe {
    package init() {}

    package func isFree(_ block: PortBlock) -> Bool { true }
}

/// A fixture that could not be set up, and why.
package struct FixtureError: Error, CustomStringConvertible {
    package let description: String

    package init(description: String) {
        self.description = description
    }
}
