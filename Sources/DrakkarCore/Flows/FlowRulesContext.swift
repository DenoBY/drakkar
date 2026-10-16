import Foundation

/// The Always rules of a flow as the context of a starting session.
package struct FlowRulesContext: Sendable, Hashable {
    /// The longest text a session gets; Claude Code keeps hook context small, so longer rules are cut.
    package static let limit = 10_000

    /// The block added to the session's context.
    package var text: String
    /// Characters of rules left out to keep within the limit; 0 when nothing was cut.
    package var omitted: Int

    /// Builds the block of the enabled `rule` lines of `flow`, in the flow's order; `nil` when the flow
    /// has no enabled rule with text.
    ///
    /// - Parameters:
    ///   - flow: The project's flow.
    ///   - limit: The longest text; rules past it are cut at a line break with a note saying so.
    package init?(flow: Flow, limit: Int = Self.limit) {
        let rules: [String] = flow.lines.compactMap { line in
            guard line.enabled, case .rule(let text) = line.kind else { return nil }
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let title = line.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "## \(title.isEmpty ? line.id : title)\n\(body)"
        }
        guard !rules.isEmpty else { return nil }
        let header = """
            Rules of the Drakkar flow "\(flow.name)" for this project; follow them. They are kept in \
            Drakkar's flow, not in files: when the user asks to change them, use Drakkar's flow tools.
            """
        let full = ([header] + rules).joined(separator: "\n\n")
        guard full.count > limit else {
            text = full
            omitted = 0
            return
        }
        let note = "\n\n[Drakkar cut the rest of the rules: they are over \(limit) characters.]"
        var kept = String(full.prefix(max(0, limit - note.count)))
        if let lineBreak = kept.lastIndex(of: "\n") {
            kept = String(kept[..<lineBreak])
        }
        text = kept + note
        omitted = full.count - kept.count
    }
}
