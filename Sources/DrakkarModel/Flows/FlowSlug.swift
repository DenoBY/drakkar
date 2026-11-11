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

    /// The longest slug ``make(fromFolded:taken:fallback:reserved:)`` returns, leaving room for a `-N` suffix within
    /// the 64 characters of a name.
    package static let maxLength = 48

    /// Makes a slug not in `taken` from `folded`, a title already lowercased and folded to Latin as far as the caller
    /// can.
    ///
    /// Anything but `a`–`z` and digits becomes `-`; a reserved prefix is dropped; a taken slug gets `-2`, `-3` and so
    /// on.
    ///
    /// - Parameters:
    ///   - folded: The folded title.
    ///   - taken: Slugs already used in the same folder.
    ///   - fallback: The slug used when the title has no usable letters; must be valid.
    ///   - reserved: The words no name may be or start with as `<word>-`.
    /// - Returns: A valid slug not in `taken`.
    package static func make(
        fromFolded folded: String,
        taken: Set<String> = [],
        fallback: String = "line",
        reserved: [String]
    ) -> String {
        var slug = ""
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        slug = trimmed(slug)
        while let word = reserved.first(where: { slug == $0 || slug.hasPrefix("\($0)-") }) {
            slug = trimmed(String(slug.dropFirst(word.count)))
        }
        slug = trimmed(String(slug.prefix(maxLength)))
        if slug.isEmpty {
            slug = fallback
        }
        guard taken.contains(slug) else { return slug }
        var number = 2
        while taken.contains("\(slug)-\(number)") {
            number += 1
        }
        return "\(slug)-\(number)"
    }

    private static func trimmed(_ slug: String) -> String {
        String(slug.drop { $0 == "-" }.reversed().drop { $0 == "-" }.reversed())
    }
}
