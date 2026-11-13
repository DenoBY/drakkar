#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `${NAME}` in a connection's settings: a secret kept in Keychain, named but never written in the file.
package enum SecretReference {
    /// Whether `name` can be a secret's name, which is also an environment variable's.
    package static func isValidName(_ name: some StringProtocol) -> Bool {
        guard let first = name.unicodeScalars.first, isNameStart(first) else { return false }
        return name.unicodeScalars.allSatisfy { isNameStart($0) || ("0"..."9").contains($0) }
    }

    /// Returns the names `text` refers to, each once, in the order they first appear.
    ///
    /// `${` without a valid name and a closing brace is plain text.
    package static func names(in text: String) -> [String] {
        var seen = Set<String>()
        return pieces(of: text)
            .compactMap { piece -> String? in
                guard case .reference(let name) = piece, seen.insert(name).inserted else { return nil }
                return name
            }
    }

    /// Returns `text` with each reference replaced by its value in `values`; a name without one stays.
    ///
    /// It goes through the text once, so a value that itself looks like `${NAME}` is not replaced.
    package static func substituting(in text: String, values: [String: String]) -> String {
        pieces(of: text)
            .map { piece in
                switch piece {
                case .literal(let text): text
                case .reference(let name): values[name] ?? "${\(name)}"
                }
            }
            .joined()
    }

    private enum Piece {
        case literal(String)
        case reference(String)
    }

    private static func pieces(of text: String) -> [Piece] {
        var pieces: [Piece] = []
        var rest = text[...]
        while let open = rest.firstRange(of: "${") {
            pieces.append(.literal(String(rest[..<open.lowerBound])))
            let after = rest[open.upperBound...]
            if let close = after.firstIndex(of: "}"), isValidName(after[..<close]) {
                pieces.append(.reference(String(after[..<close])))
                rest = after[after.index(after: close)...]
            } else {
                pieces.append(.literal("${"))
                rest = after
            }
        }
        pieces.append(.literal(String(rest)))
        return pieces
    }

    private static func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || scalar == "_"
    }
}
