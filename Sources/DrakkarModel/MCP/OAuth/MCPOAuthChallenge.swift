#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `Bearer` challenge of a 401's `WWW-Authenticate`: where the resource's metadata is and what it asks for.
package struct MCPOAuthChallenge: Sendable, Hashable {
    /// `resource_metadata`: the address of the resource's metadata (RFC 9728).
    package var resourceMetadata: String?
    /// `scope`: the scopes to ask for, separated by spaces.
    package var scope: String?
    /// `error`, such as `invalid_token`.
    package var error: String?

    package init(resourceMetadata: String? = nil, scope: String? = nil, error: String? = nil) {
        self.resourceMetadata = resourceMetadata
        self.scope = scope
        self.error = error
    }

    /// Reads the `Bearer` challenge of a `WWW-Authenticate` value, among any others it holds.
    ///
    /// - Parameter header: The header's value.
    /// - Returns: The challenge, `nil` when there is no `Bearer` one.
    package static func parse(_ header: String) -> MCPOAuthChallenge? {
        var scanner = Scanner(Array(header.unicodeScalars))
        var bearer: [String: String]?
        var inBearer = false
        while let word = scanner.nextWord() {
            if scanner.take("=") {
                let value = scanner.nextValue()
                if inBearer, bearer?[word.lowercased()] == nil { bearer?[word.lowercased()] = value }
            } else {
                // A word without `=` starts the next challenge; a token68 after a scheme reads as one, harmlessly.
                inBearer = word.lowercased() == "bearer" && bearer == nil
                if inBearer { bearer = [:] }
            }
        }
        return bearer.map {
            MCPOAuthChallenge(
                resourceMetadata: $0["resource_metadata"].flatMap { $0.isEmpty ? nil : $0 },
                scope: $0["scope"].flatMap { $0.isEmpty ? nil : $0 },
                error: $0["error"]
            )
        }
    }

    private struct Scanner {
        private let scalars: [Unicode.Scalar]
        private var index = 0

        init(_ scalars: [Unicode.Scalar]) {
            self.scalars = scalars
        }

        mutating func nextWord() -> String? {
            while index < scalars.count, [" ", "\t", ","].contains(scalars[index]) { index += 1 }
            guard index < scalars.count else { return nil }
            let word = token()
            if word.isEmpty {
                index += 1
                return nextWord()
            }
            skipSpaces()
            return word
        }

        mutating func take(_ scalar: Unicode.Scalar) -> Bool {
            guard index < scalars.count, scalars[index] == scalar else { return false }
            index += 1
            skipSpaces()
            return true
        }

        mutating func nextValue() -> String {
            guard index < scalars.count, scalars[index] == "\"" else { return token() }
            index += 1
            var value = String.UnicodeScalarView()
            while index < scalars.count, scalars[index] != "\"" {
                if scalars[index] == "\\", index + 1 < scalars.count { index += 1 }
                value.append(scalars[index])
                index += 1
            }
            index += 1
            return String(value)
        }

        private mutating func token() -> String {
            var token = String.UnicodeScalarView()
            while index < scalars.count, ![" ", "\t", ",", "=", "\""].contains(scalars[index]) {
                token.append(scalars[index])
                index += 1
            }
            return String(token)
        }

        private mutating func skipSpaces() {
            while index < scalars.count, [" ", "\t"].contains(scalars[index]) { index += 1 }
        }
    }
}
