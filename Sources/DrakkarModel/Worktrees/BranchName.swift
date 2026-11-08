#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Branch names for workspaces: `type/slug`, made from a name or a session title.
package enum BranchName {
    /// The branch types offered before the user edits the list in Settings.
    package static let defaultTypes = ["feature", "fix", "chore", "refactor", "docs", "test"]
    /// The default types of older versions; a saved list equal to it is the default, not a choice.
    package static let oldDefaultTypes = ["feature", "fix", "chore", "refactor", "docs"]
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
