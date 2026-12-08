#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A POST of the sign-in, ready for whichever machine sends it.
///
/// The body can hold a code, a token or a client secret: neither this type nor its parts print or reflect it.
package struct MCPOAuthRequest: Sendable, Hashable {
    package var url: URL
    package var headers: [String: String]
    package var body: Data

    package init(url: URL, headers: [String: String], body: Data) {
        self.url = url
        self.headers = headers
        self.body = body
    }

    /// Makes a form POST (`application/x-www-form-urlencoded`).
    ///
    /// - Parameters:
    ///   - url: Where it goes.
    ///   - fields: The fields, in order; a `nil` value leaves its field out.
    ///   - headers: More headers.
    /// - Returns: The request.
    static func form(
        _ url: URL,
        _ fields: [(String, String?)],
        headers: [String: String] = [:]
    ) -> MCPOAuthRequest {
        let body = MCPOAuthForm.encode(fields)
        var all = headers
        all["Content-Type"] = "application/x-www-form-urlencoded"
        all["Accept"] = "application/json"
        return MCPOAuthRequest(url: url, headers: all, body: Data(body.utf8))
    }
}

extension MCPOAuthRequest: CustomStringConvertible, CustomReflectable {
    package var description: String { "POST \(url.absoluteString)" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The form encoding of OAuth bodies and queries.
enum MCPOAuthForm {
    static func encode(_ fields: [(String, String?)]) -> String {
        fields.compactMap { name, value in value.map { "\(escaped(name))=\(escaped($0))" } }.joined(separator: "&")
    }

    /// `text` with everything but letters, digits and `-._~` percent-encoded, which every reader of a form takes.
    static func escaped(_ text: String) -> String {
        var escaped = ""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
                UInt8(ascii: "~"):
                escaped.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                escaped += "%" + String(Self.hexDigits[Int(byte >> 4)]) + String(Self.hexDigits[Int(byte & 0x0f)])
            }
        }
        return escaped
    }

    private static let hexDigits = Array("0123456789ABCDEF")
}

/// Base64 with the URL's alphabet and no padding (RFC 4648 §5), as PKCE and random values use it.
enum MCPOAuthBase64URL {
    static func encode(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacing("+", with: "-")
            .replacing("/", with: "_")
            .replacing("=", with: "")
    }
}

/// A PKCE pair (RFC 7636): the verifier this machine keeps and its S256 challenge, which goes to the browser.
package struct MCPOAuthPKCE: Sendable, Hashable {
    package let verifier: String

    package init(verifier: String) {
        self.verifier = verifier
    }

    /// Makes a fresh verifier of 32 random bytes.
    package static func make() -> MCPOAuthPKCE {
        var generator = SystemRandomNumberGenerator()
        return make(using: &generator)
    }

    /// Makes a verifier from `generator`.
    package static func make(using generator: inout some RandomNumberGenerator) -> MCPOAuthPKCE {
        MCPOAuthPKCE(verifier: MCPOAuthRandom.token(using: &generator))
    }

    /// The S256 challenge: the verifier's SHA-256 in base64url.
    package var challenge: String {
        MCPOAuthBase64URL.encode(SHA256Digest.digest(of: Data(verifier.utf8)))
    }
}

extension MCPOAuthPKCE: CustomStringConvertible, CustomReflectable {
    package var description: String { "PKCE" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Random values of a sign-in, such as its `state`.
package enum MCPOAuthRandom {
    /// Returns 32 random bytes in base64url.
    package static func token() -> String {
        var generator = SystemRandomNumberGenerator()
        return token(using: &generator)
    }

    /// Returns 32 bytes from `generator` in base64url.
    package static func token(using generator: inout some RandomNumberGenerator) -> String {
        MCPOAuthBase64URL.encode((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
