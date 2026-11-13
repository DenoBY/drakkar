import Foundation

/// What a server's name may be: the user picks it at Connect a server and may change it on its page, and the labels
/// `· <machine>`, the menus and the notices show it.
package enum ServerName {
    /// The longest name, in characters: a label longer than that crowds the row it marks.
    package static let maxLength = 40

    /// `name` without the spaces at its ends, as it is kept.
    package static func trimmed(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces)
    }

    /// Why `name` can't be a server's name, in a short sentence; `nil` when it can.
    ///
    /// - Parameters:
    ///   - name: The name typed; the spaces at its ends do not count.
    ///   - others: The names of the other machines, this Mac's among them: no two machines share a name, whatever
    ///     their case.
    /// - Returns: The problem, such as `Another machine is named hetzner.`
    package static func problem(_ name: String, others: [String]) -> String? {
        let name = trimmed(name)
        guard let first = name.first else { return "The name can't be empty." }
        if name.count > maxLength { return "The name is longer than \(maxLength) characters." }
        guard isLetterOrDigit(first) else { return "Start the name with a letter or a digit." }
        guard name.allSatisfy({ isLetterOrDigit($0) || " .-_".contains($0) }) else {
            return "Use letters, digits, spaces, . - and _ in the name."
        }
        let lowered = name.lowercased()
        if let other = others.first(where: { $0.lowercased() == lowered }) {
            return "Another machine is named \(other)."
        }
        return nil
    }

    private static func isLetterOrDigit(_ character: Character) -> Bool {
        character.isLetter || (character.isASCII && character.isNumber)
    }
}
