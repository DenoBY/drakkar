#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// File and folder names of flows and lines: kebab-case, made from a title.
///
/// Names also become skill and agent names in the plugins Drakkar builds for the agents, which may reserve
/// words as their prefixes (``FlowDialect/reservedNames``): such a name carries none.
package enum FlowSlug {
    /// Whether `slug` can name a flow or a line: kebab-case, at most 64 characters, no reserved prefix.
    ///
    /// - Parameters:
    ///   - slug: The name to check.
    ///   - reserved: The words no name may be or start with as `<word>-`.
    /// - Returns: True when it can.
    package static func isValid(_ slug: String, reserved: [String]) -> Bool {
        guard !slug.isEmpty, slug.count <= 64, !slug.hasPrefix("-"), !slug.hasSuffix("-"), !slug.contains("--")
        else { return false }
        let allowed = slug.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
        return allowed && !reserved.contains { slug == $0 || slug.hasPrefix("\($0)-") }
    }
}
