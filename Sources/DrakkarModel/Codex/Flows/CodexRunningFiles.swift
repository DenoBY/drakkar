enum CodexRunningFiles {
    /// The file of a subagent, whatever it says.
    ///
    /// It is a layer of Codex's config, which may set the sandbox and approvals, start MCP servers and hold hooks, and
    /// Drakkar reads no TOML.
    static func subagent(_ line: FlowLine) -> String {
        "\(line.place.mainFileName) (it can set permissions, MCP servers and hooks)\n\(line.text)"
    }

    /// Header fields a new Codex may act on.
    static func header(_ line: FlowLine) -> [String] {
        let header = Frontmatter.split(line.text).0
        if !header.isPlain { return ["a header Drakkar cannot read"] }
        return header.keys.filter { !SharedSkill.fields.contains($0) }.map { "unknown header key \($0)" }
    }

    /// The files Codex reads as it loads the skill besides its text: `agents/openai.yaml` may name MCP servers it starts,
    /// by command, and a `SKILL.md` deeper in is a skill of its own, with the same.
    static func skillSettings(_ files: [FlowLineFile]) -> [String] {
        files.compactMap { file in
            let parts = file.path.split(separator: "/")
            let isSettings = parts.dropLast().contains { $0.equalsIgnoringCase("agents") }
            let isSkill = parts.last?.equalsIgnoringCase("SKILL.md") == true
            guard isSettings || isSkill else { return nil }
            if !isSkill, parts.count == 2, parts[1].equalsIgnoringCase("openai.yaml"), onlyDescribes(file) {
                return nil
            }
            return "\(file.path) (it can set up MCP servers)"
        }
    }

    /// True when every top-level key of the YAML is one that shows the skill or says when to load it.
    private static func onlyDescribes(_ file: FlowLineFile) -> Bool {
        guard let text = String(bytes: file.data, encoding: .utf8) else { return false }
        // YAML breaks lines at a lone CR and at Unicode's own breaks too.
        let otherBreaks: Set<Unicode.Scalar> = ["\r", "\u{85}", "\u{2028}", "\u{2029}"]
        guard !text.unicodeScalars.contains(where: otherBreaks.contains) else { return false }
        let lines = text.split(separator: "\n").filter { line in
            line.contains { $0 != " " && $0 != "\t" }
        }
        let top = lines.filter { !$0.hasPrefix("#") && !$0.hasPrefix(" ") }
        guard let first = lines.first(where: { !$0.hasPrefix("#") }), first == top.first else { return lines.isEmpty }
        return top.allSatisfy { $0.hasPrefix("interface:") || $0.hasPrefix("policy:") }
    }
}
