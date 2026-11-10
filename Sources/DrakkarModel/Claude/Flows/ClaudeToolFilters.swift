#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The tools of an around-tools flow check as Claude Code's hooks filter them: a `matcher` on the tool name and an
/// `if` with one permission rule.
package enum ClaudeToolFilters {
    /// One hook's filter on tool calls: `matcher` on the tool name, `if` with one permission rule.
    package struct Filter: Hashable, Sendable {
        package var matcher: String?
        package var rule: String?

        package init(matcher: String? = nil, rule: String? = nil) {
            self.matcher = matcher
            self.rule = rule
        }
    }

    /// Whether a call of `tool` is one the hooks of `tools` fire for, by tool name only: the pattern of
    /// `Tool: pattern` is Claude Code's to match.
    ///
    /// A name with characters other than letters, digits and `_` is a regular expression, as in a
    /// `matcher`; `*` is every tool.
    package static func matches(tool: String?, tools: String) -> Bool {
        filters(tools).contains { filter in
            guard let matcher = filter.matcher else { return true }
            guard let tool else { return false }
            return matcher.split(separator: "|").map(String.init).contains { name in
                if name == "*" { return true }
                if name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { return name == tool }
                // A name that is no regular expression matches no tool.
                guard let expression = try? Regex(name) else { return false }
                return tool.contains(expression)
            }
        }
    }

    /// Turns the tools of an around-tools check into hook filters.
    ///
    /// Items are separated by commas. A plain name (`Edit`, `mcp__drakkar__list_workspaces`; `|` also
    /// separates names) joins the one `matcher` of all plain names. `Tool: pattern` or
    /// `Tool(pattern)` gets its own filter. For Bash a `*` glued to the end of the pattern gets a space
    /// before it (`git commit*` → `git commit *`), as Claude Code's rule syntax wants a word boundary.
    ///
    /// - Returns: The filters; one without a matcher (every tool) for empty `tools`.
    package static func filters(_ tools: String) -> [Filter] {
        var names: [String] = []
        var patterned: [Filter] = []
        for item in tools.split(separator: ",") {
            let text = item.trimming(.whitespaces)
            if let (tool, pattern) = splitPattern(text) {
                patterned.append(Filter(matcher: tool, rule: "\(tool)(\(normalized(pattern, for: tool)))"))
            } else {
                names += text.split(separator: "|").map { $0.trimming(.whitespaces) }.filter { !$0.isEmpty }
            }
        }
        var filters: [Filter] = []
        if !names.isEmpty {
            var seen: Set<String> = []
            filters.append(Filter(matcher: names.filter { seen.insert($0).inserted }.joined(separator: "|")))
        }
        filters += patterned
        return filters.isEmpty ? [Filter()] : filters
    }

    /// `Tool: pattern` or `Tool(pattern)` split in two; `nil` for a plain name.
    ///
    /// `Tool(pattern)` is tried first when its `(` comes before any `:`, so Claude Code's own prefix
    /// form `Bash(git commit:*)` keeps the colon in its pattern.
    package static func splitPattern(_ text: String) -> (String, String)? {
        let colon = text.firstIndex(of: ":")
        if text.hasSuffix(")"), let open = text.firstIndex(of: "("), colon.map({ open < $0 }) ?? true {
            let tool = text[..<open].trimming(.whitespaces)
            let pattern = text[text.index(after: open)..<text.index(before: text.endIndex)]
            guard !tool.isEmpty, !pattern.isEmpty else { return nil }
            return (tool, String(pattern))
        }
        if let colon {
            let tool = text[..<colon].trimming(.whitespaces)
            let pattern = text[text.index(after: colon)...].trimming(.whitespaces)
            guard !tool.isEmpty, !pattern.isEmpty, !tool.contains(" ") else { return nil }
            return (tool, pattern)
        }
        return nil
    }

    private static func normalized(_ pattern: String, for tool: String) -> String {
        guard tool == "Bash", pattern.count > 1, pattern.hasSuffix("*") else { return pattern }
        let before = pattern.dropLast()
        guard let last = before.last, !last.isWhitespace, last != ":" else { return pattern }
        return before + " *"
    }
}
