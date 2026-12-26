#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The Always rules of a flow as the context of a starting session.
package struct FlowRulesContext: Sendable, Hashable {
    /// The last line of the block: where the flow lives and that only the user changes it.
    package static let toolsLine =
        "Drakkar flows hold how you work in this project; change them only with the drakkar flow tools, "
        + "and only when the user asks."

    /// The block added to the session's context.
    package var text: String
    /// Characters of rules left out to keep within the limit; 0 when nothing was cut.
    package var omitted: Int

    /// Builds the block of the enabled rules of `flow` for `agent`, in the flow's order, ending with ``toolsLine``; a
    /// flow with lines on for it but no rule gets ``toolsLine`` alone, a flow with none gets `nil`: the agent then works
    /// as it does without Drakkar.
    ///
    /// - Parameters:
    ///   - flow: The project's flow.
    ///   - agent: The agent whose session starts.
    ///   - limit: The longest text the agent takes (`FlowDialect.rulesLimit`), `nil` for any; rules past it are cut
    ///     at a line break with a note saying so.
    package init?(flow: Flow, agent: AgentKind, limit: Int?) {
        let lines = flow.working(for: agent)
        guard !lines.isEmpty else { return nil }
        let rules: [String] = lines.compactMap { line in
            guard line.kind == .rule else { return nil }
            let body = line.text.trimming(.whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            let title = line.title.trimming(.whitespacesAndNewlines)
            return "## \(title.isEmpty ? line.place.name : title)\n\(body)"
        }
        let ending = "\n\n" + Self.toolsLine
        guard !rules.isEmpty else {
            text = Self.toolsLine
            omitted = 0
            return
        }
        let header = "Rules of the Drakkar flow \"\(flow.name)\" for this project; follow them."
        let full = ([header] + rules).joined(separator: "\n\n")
        guard let limit, full.count + ending.count > limit else {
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
