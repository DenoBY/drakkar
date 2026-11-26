#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What this Mac's agent files take from the app: the `claude` shim of its shells.
///
/// The app makes it (`MacAgentSetup.thisMac`), the host writes the files from it: one place for the composition root
/// and the tests of the files.
package struct MacAgentSetup: Sendable, Hashable {
    /// The `claude` shim of the app's shells.
    package struct Shim: Sendable, Hashable {
        /// Where the shim goes.
        package var file: URL
        /// The install folders' `claude` it tries when `claude` is not on `PATH`.
        package var fallbacks: [String]
        /// The program it runs whatever `PATH` holds, such as a scenario's stand-in; `nil` looks for the user's.
        package var claude: URL?

        package init(file: URL, fallbacks: [String], claude: URL? = nil) {
            self.file = file
            self.fallbacks = fallbacks
            self.claude = claude
        }
    }

    /// The shim; `nil` writes none.
    package var shim: Shim?

    package init(shim: Shim?) {
        self.shim = shim
    }
}
