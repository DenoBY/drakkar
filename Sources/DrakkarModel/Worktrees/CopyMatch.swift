#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a copy pattern of Workspace settings finds in the main checkout.
package enum CopyMatch: Sendable, Hashable, Codable {
    /// Files a glob such as `.env*` matches; zero shows as not found.
    case files(Int)
    /// One file.
    case file
    /// A folder, cloned whole.
    case folder
    /// Nothing at that path.
    case notFound
    /// A pattern that cannot be checked by a look at the folder, such as a `!` negation.
    case unknown
}
