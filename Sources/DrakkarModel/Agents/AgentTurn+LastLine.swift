extension AgentTurn {
    package var lastLine: String? {
        let told: String? =
            switch displayStatus.category {
            case .needsYou: ask?.summary ?? statusDetail
            case .working, .waiting: statusDetail
            case .done: lastTurnEnd?.message.map(PlainMarkdown.text)
            case .failure: (lastTurnEnd?.failure ?? lastTurnEnd?.message).map(PlainMarkdown.text)
            case .limit, .idle: nil
            }
        return told.flatMap(Self.listedLine)
    }

    /// Short whatever a hook brought: the snapshot of all the agents has to fit an RPC frame.
    package static func listedLine(of text: String) -> String? {
        let mostScalars = 200
        let lines = text.split(whereSeparator: \.isNewline).lazy.map { String($0).trimming(.whitespaces) }
        guard let line = lines.first(where: { !$0.isEmpty }) else { return nil }
        guard line.unicodeScalars.count > mostScalars else { return line }
        return String(String.UnicodeScalarView(line.unicodeScalars.prefix(mostScalars - 1))) + "…"
    }
}
