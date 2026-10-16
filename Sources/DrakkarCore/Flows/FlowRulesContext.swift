import Foundation

/// The Always rules of a flow as the context of a starting session.
package struct FlowRulesContext: Sendable, Hashable {
    /// The longest text a session gets; Claude Code keeps hook context small, so longer rules are cut.
    package static let limit = 10_000

    /// The last line of the block: where the flow lives and that only the user changes it.
    package static let toolsLine =
        "Drakkar flows hold how you work in this project; change them only with the drakkar flow tools, "
        + "and only when the user asks."

    /// The block added to the session's context.
    package var text: String
    /// Characters of rules left out to keep within the limit; 0 when nothing was cut.
    package var omitted: Int

    /// Builds the block of the enabled `rule` lines of `flow`, in the flow's order, ending with
    /// ``toolsLine``; a flow with enabled lines but no rule gets ``toolsLine`` alone, a flow with no
    /// enabled line gets `nil`: the agent then works as it does without Drakkar.
    ///
    /// - Parameters:
    ///   - flow: The project's flow.
    ///   - limit: The longest text; rules past it are cut at a line break with a note saying so.
    package init?(flow: Flow, limit: Int = Self.limit) {
        guard flow.lines.contains(where: \.enabled) else { return nil }
        let rules: [String] = flow.lines.compactMap { line in
            guard line.enabled, case .rule(let text) = line.kind else { return nil }
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let title = line.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return "## \(title.isEmpty ? line.id : title)\n\(body)"
        }
        let ending = "\n\n" + Self.toolsLine
        guard !rules.isEmpty else {
            text = Self.toolsLine
            omitted = 0
            return
        }
        let header = "Rules of the Drakkar flow \"\(flow.name)\" for this project; follow them."
        let full = ([header] + rules).joined(separator: "\n\n")
        guard full.count + ending.count > limit else {
            text = full + ending
            omitted = 0
            return
        }
        let note = "\n\n[Drakkar cut the rest of the rules: they are over \(limit) characters.]"
        var kept = String(full.prefix(max(0, limit - note.count - ending.count)))
        if let lineBreak = kept.lastIndex(of: "\n") {
            kept = String(kept[..<lineBreak])
        }
        text = kept + note + ending
        omitted = full.count - kept.count
    }
}
