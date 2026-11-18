#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The environment the server of an MCP or SSH connection belongs to, as the user marks it; a plain secret has none.
///
/// In the order from the safest to the most dangerous, as the menu lists them.
package enum ServerEnvironment: String, Sendable, Hashable, Codable, CaseIterable {
    case local
    case development
    case testing
    case staging
    case production

    /// Reads a value a file holds; one this Drakkar does not know reads as none.
    package init?(word: String?) {
        guard let word, let environment = ServerEnvironment(rawValue: word) else { return nil }
        self = environment
    }
}
