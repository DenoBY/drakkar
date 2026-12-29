extension AgentTurn {
    /// What stands for the agent in a list, by the status it shows: what it asks, runs, said last or failed with.
    package var lastLine: String? {
        switch displayStatus.category {
        case .needsYou: ask?.summary ?? statusDetail
        case .working, .waiting: statusDetail
        case .done: lastTurnEnd?.message.flatMap(Self.firstLine)
        case .failure: (lastTurnEnd?.failure ?? lastTurnEnd?.message).flatMap(Self.firstLine)
        case .limit, .idle: nil
        }
    }

    private static func firstLine(of text: String) -> String? {
        let mostCharacters = 200
        let lines = text.split(whereSeparator: \.isNewline).lazy.map { String($0).trimming(.whitespaces) }
        guard let line = lines.first(where: { !$0.isEmpty }) else { return nil }
        return line.count > mostCharacters ? line.prefix(mostCharacters - 1) + "…" : line
    }
}
