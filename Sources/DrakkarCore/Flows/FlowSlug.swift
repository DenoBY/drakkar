import Foundation

/// File and folder names of flows and lines: kebab-case, made from a title.
///
/// Names also become skill and agent names in the plugin Drakkar builds for claude, which reserves
/// the `claude-` and `anthropic-` prefixes.
package enum FlowSlug {
    /// The longest slug `make` returns, leaving room for a `-N` suffix within Claude Code's 64.
    package static let maxLength = 48
    private static let reservedWords = ["claude", "anthropic"]

    /// Makes a slug from `title` that is not in `taken`.
    ///
    /// Letters are transliterated to Latin and lowercased, anything else becomes `-`; a reserved
    /// prefix is dropped; a taken slug gets `-2`, `-3` and so on.
    ///
    /// - Parameters:
    ///   - title: The name the user typed.
    ///   - taken: Slugs already used in the same folder.
    ///   - fallback: The slug used when the title has no usable letters; must be valid.
    /// - Returns: A valid slug not in `taken`.
    package static func make(from title: String, taken: Set<String> = [], fallback: String = "line") -> String {
        let latin = title.applyingTransform(.toLatin, reverse: false) ?? title
        let folded = latin.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        var slug = ""
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug += "-"
            }
        }
        slug = trimmed(slug)
        while let word = reservedWords.first(where: { slug == $0 || slug.hasPrefix("\($0)-") }) {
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

    /// Whether `slug` can name a flow or a line: kebab-case, at most 64 characters, no reserved prefix.
    package static func isValid(_ slug: String) -> Bool {
        guard !slug.isEmpty, slug.count <= 64, !slug.hasPrefix("-"), !slug.hasSuffix("-"), !slug.contains("--")
        else { return false }
        let allowed = slug.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
        return allowed && !reservedWords.contains { slug == $0 || slug.hasPrefix("\($0)-") }
    }

    private static func trimmed(_ slug: String) -> String {
        slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
