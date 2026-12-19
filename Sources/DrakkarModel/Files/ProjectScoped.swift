#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What reaches a machine's files for the projects on it: over a connection the host keeps each call in the places of
/// the project it serves.
package protocol ProjectScoped: Sendable {
    /// The same for the calls of the project at `root`.
    func serving(project root: URL) -> Self
}

extension ProjectScoped {
    /// Itself: what reads its own machine's disk serves every project alike.
    package func serving(project root: URL) -> Self { self }
}
