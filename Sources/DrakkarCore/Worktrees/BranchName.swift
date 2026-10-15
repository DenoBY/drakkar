import Foundation

/// Branch names for workspaces: `type/slug`, made from a name or a session title.
package enum BranchName {
    /// The branch types offered before the user edits the list in Settings.
    package static let defaultTypes = ["feature", "fix", "chore", "refactor", "docs", "test"]
    /// The default types of older versions; a saved list equal to it is the default, not a choice.
    package static let oldDefaultTypes = ["feature", "fix", "chore", "refactor", "docs"]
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

    /// Returns whether git accepts the name as a branch (`git check-ref-format --branch`).
    package static func isValid(_ name: String) -> Bool {
        let forbiddenNames: Set<String> = ["", "@", "HEAD"]
        let forbiddenParts = ["..", "@{", "//"]
        let forbiddenCharacters: Set<Character> = [" ", "~", "^", ":", "?", "*", "[", "\\"]
        if forbiddenNames.contains(name) || name.hasPrefix("-") || name.hasPrefix("/") || name.hasSuffix("/")
            || name.hasSuffix(".") || forbiddenParts.contains(where: name.contains)
        {
            return false
        }
        let hasForbiddenCharacter = name.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || forbiddenCharacters.contains(Character(scalar))
        }
        return !hasForbiddenCharacter
            && name.split(separator: "/").allSatisfy { !$0.hasPrefix(".") && !$0.hasSuffix(".lock") }
    }

    /// Returns the branch without its type: `login-redirect` for `feature/login-redirect`; a branch
    /// without one comes back as it is.
    package static func withoutType(_ branch: String) -> String {
        guard let slash = branch.firstIndex(of: "/") else { return branch }
        let rest = branch[branch.index(after: slash)...]
        return rest.isEmpty ? branch : String(rest)
    }
}
