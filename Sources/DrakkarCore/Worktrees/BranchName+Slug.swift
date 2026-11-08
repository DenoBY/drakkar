import DrakkarModel
import Foundation

extension BranchName {
    /// The longest slug made from a title.
    package static let maxSlugLength = 50

    /// Returns `type/slug`, or just the slug when there is no type.
    ///
    /// - Returns: An empty string when the name has nothing a slug can keep.
    package static func compose(type: String?, name: String) -> String {
        let slug = slug(from: name)
        let type = type?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !slug.isEmpty else {
            return ""
        }
        return type.isEmpty ? slug : "\(type)/\(slug)"
    }

    /// Returns a lowercase ASCII slug of a title, words joined by `-`.
    ///
    /// Non-Latin scripts are transliterated, so a Russian title still gives a readable branch.
    package static func slug(from title: String, maxLength: Int = maxSlugLength) -> String {
        let latin = title.applyingTransform(.toLatin, reverse: false) ?? title
        let ascii = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        var slug = ""
        for character in ascii.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        if slug.count > maxLength {
            slug = String(slug.prefix(maxLength))
            // Cut at the last word boundary, unless that loses most of the slug.
            if let dash = slug.lastIndex(of: "-"), slug.distance(from: slug.startIndex, to: dash) >= maxLength / 2 {
                slug = String(slug[..<dash])
            }
        }
        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        return slug
    }
}
