#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What `codex login` prints, read for its page and code.
package enum CodexSignInText {
    package struct DeviceCode: Sendable, Hashable {
        package var page: String
        package var code: String
        package var lifetime: Duration
    }

    /// The page and the code of `codex login --device-auth`, once it printed the whole of them.
    package static func deviceCode(in output: String) -> DeviceCode? {
        let text = plain(output)
        guard let page = text.firstMatch(of: /https:\/\/[^\s]+/),
            let code = text[page.range.upperBound...].firstMatch(of: /(?m)^\s*([A-Z0-9]{4,}-[A-Z0-9]{4,})[ \t\r]*\n/)
        else { return nil }
        let minutes = text.firstMatch(of: /expires in (\d{1,3}) minutes/.asciiOnlyDigits()).flatMap { Int($0.1) }
        return DeviceCode(page: String(page.0), code: String(code.1), lifetime: .seconds((minutes ?? 15) * 60))
    }

    /// Whether OpenAI refused to give a code to this machine: it does not serve every country and network.
    package static func isRefusal(_ output: String) -> Bool {
        output.contains("status 403")
    }

    /// The last lines of `output` for a person, no code in them.
    package static func failure(in output: String) -> String {
        plain(output).split(whereSeparator: \.isNewline).suffix(2).map(String.init).joined(separator: "\n")
            .replacing(/[A-Z0-9]{4,}-[A-Z0-9]{4,}/, with: "…")
    }

    /// Whether what Codex says of a failure means that its sign-in is over, not that the network is.
    package static func saysSignInIsOver(_ refusal: String) -> Bool {
        refusal.contains("sign in again") || refusal.contains(/\b401\b/)
    }

    private static func plain(_ output: String) -> String {
        output.replacing(/\u{1B}\[[0-9;]*m/, with: "")
    }
}
