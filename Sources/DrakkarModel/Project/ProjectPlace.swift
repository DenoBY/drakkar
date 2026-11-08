#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The main checkout of a project on one machine; a project has at most one place per machine.
package struct ProjectPlace: Sendable, Hashable {
    /// The machine the checkout is on.
    package var hostId: HostID
    /// The checkout's folder on that machine.
    package var path: URL

    package init(hostId: HostID, path: URL) {
        self.hostId = hostId
        self.path = path
    }
}
